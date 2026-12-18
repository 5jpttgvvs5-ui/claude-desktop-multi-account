import AppKit
import CoreServices
import Darwin
import UniformTypeIdentifiers

struct AppError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

@discardableResult
func run(_ exe: String, _ args: [String]) -> (status: Int32, out: String) {
    let p = Process(), pipe = Pipe()
    p.executableURL = URL(fileURLWithPath: exe)
    p.arguments = args
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return (-1, "") }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus, String(decoding: data, as: UTF8.self))
}

@MainActor
final class Manager: ObservableObject {
    static let shared = Manager()

    @Published var accounts: [Account] = Registry.load()
    @Published var running: [String: Int] = [:]
    @Published var handler: String = ""
    @Published var error: String?
    @Published var showAdd = false
    @Published private var callbackQueue = CallbackQueue()
    @Published private(set) var callbackDeliveryInProgress = false
    @Published private(set) var callbackAwaitingConfirmationFor: String?
    @Published private(set) var processInspectionUnavailable = false
    @Published private(set) var processInspectionWarning: String?
    @Published private(set) var profileOperations: [String: String] = [:]
    @Published private(set) var startupRecoveryInProgress = true
    @Published private(set) var startupRecoveryWarning: String?
    private var didRunStartupRecovery = false

    var pendingCallbacks: [PendingCallback] { callbackQueue.items }
    var pendingLink: URL? { callbackQueue.items.first?.url }
    var selfID: String { Bundle.main.bundleIdentifier ?? "app.claude.multimanager" }
    var routingOn: Bool { handler == selfID }
    var sourceVersion: String? { Paths.sourceApp.flatMap(bundleVersion) }

    /// Reconcile interrupted file swaps and delete only orphaned, app-owned scratch directories.
    func recoverInterruptedOperations() {
        guard !didRunStartupRecovery else { return }
        didRunStartupRecovery = true
        startupRecoveryInProgress = true
        Task { @MainActor in
            let messages = await Task.detached(priority: .utility) {
                let accounts = Registry.load()
                var recoveryMessages: [String] = []
                do {
                    let snapshot = try ProcessInspector.claudeProcesses()
                    recoveryMessages += AccountFiles.recoverInterruptedChanges(for: accounts, processes: snapshot)
                    recoveryMessages += ProfileBackup.recoverInterruptedRestores(accounts: accounts, processes: snapshot)
                } catch {
                    recoveryMessages.append("App and profile recovery skipped because Claude process state could not be verified.")
                }
                let removedScratch = ProfileBackup.cleanupOrphanedScratchDirectories()
                if !removedScratch.isEmpty {
                    recoveryMessages.append("Removed \(removedScratch.count) abandoned temporary backup/restore folder(s).")
                }
                return recoveryMessages
            }.value
            self.startupRecoveryWarning = messages.isEmpty ? nil : messages.joined(separator: " ")
            self.startupRecoveryInProgress = false
            self.refresh()
        }
    }

    // MARK: process state

    private func processes() throws -> [ClaudeProcess] { try ProcessInspector.claudeProcesses() }

    private func pid(of account: Account, in processes: [ClaudeProcess]) -> Int? {
        let expectedExecutable = account.appPath + "/Contents/MacOS/Claude"
        let expectedDirectory = account.dataDir ?? (Paths.appSupport + "/Claude")
        return processes.first {
            ProcessInspector.matchesProfile(
                $0,
                pid: $0.pid,
                executablePath: expectedExecutable,
                dataDirectory: expectedDirectory
            )
        }?.pid
    }
    private func refresh(using processes: [ClaudeProcess]) {
        processInspectionUnavailable = false
        processInspectionWarning = nil

        for account in accounts where account.dataDir != nil {
            let executable = account.appPath + "/Contents/MacOS/Claude"
            if processes.contains(where: {
                ProcessInspector.hasMisconfiguredProfileArgument(
                    $0,
                    executablePath: executable,
                    dataDirectory: ProfileBackup.dataDirectory(for: account)
                )
            }) {
                processInspectionUnavailable = true
                processInspectionWarning = "Claude for \(account.name) is running without its expected profile argument. Quit that Claude window before continuing; a Claude update may have dropped --user-data-dir."
                running = [:]
                return
            }
        }

        var detected: [String: Int] = [:]
        for account in accounts {
            if let pid = pid(of: account, in: processes) { detected[account.name] = pid }
        }
        if detected != running { running = detected }
    }

    func refresh() {
        expirePendingCallbacks()
        do { refresh(using: try processes()) }
        catch {
            processInspectionUnavailable = true
            processInspectionWarning = error.localizedDescription
            running = [:]
        }
        let current = currentHandler()
        if current != handler { handler = current }
    }

    // MARK: copies of Claude.app

    func bundleVersion(_ app: String) -> String? {
        (NSDictionary(contentsOfFile: app + "/Contents/Info.plist")?["CFBundleVersion"] as? String)
    }

    private func clone(_ a: Account) async throws {
        guard let src = Paths.sourceApp,
              (try? FileManager.default.destinationOfSymbolicLink(atPath: src)) == nil,
              bundleIdentifier(src) == Paths.claudeBundleID else {
            throw AppError(message: "The source Claude app is missing, redirected, or has an unexpected bundle identifier.")
        }
        let parent = (a.appPath as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
        let fm = FileManager.default
        let suffix = UUID().uuidString
        let temporary = parent + "/.Claude-" + suffix + ".new"
        let rollback = parent + "/.Claude-" + suffix + ".previous"
        var movedCurrent = false
        var installedNew = false
        let copyResult = await Task.detached(priority: .userInitiated) {
            run("/bin/cp", ["-Rc", src, temporary])
        }.value
        guard copyResult.status == 0 else {
            try? fm.removeItem(atPath: temporary)
            throw AppError(message: "Could not clone Claude.app.")
        }
        do {
            // The APFS clone can take long enough for another launcher to start this profile.
            // Recheck the live process table immediately before replacing the executable bundle.
            let latestProcesses = try processes()
            refresh(using: latestProcesses)
            guard !processInspectionUnavailable else {
                throw AppError(message: processInspectionWarning ?? "Claude process state is unavailable; app-copy replacement was cancelled.")
            }
            let profileDirectory = ProfileBackup.dataDirectory(for: a)
            if let runningProcess = latestProcesses.first(where: {
                ProcessInspector.mayBeUsingProfile($0, dataDirectory: profileDirectory)
            }) {
                throw AppError(message: "\(a.name) started while its app copy was being prepared (PID \(runningProcess.pid)). The existing app copy was left untouched.")
            }

            if fm.fileExists(atPath: a.appPath) {
                try fm.moveItem(atPath: a.appPath, toPath: rollback)
                movedCurrent = true
            }
            try fm.moveItem(atPath: temporary, toPath: a.appPath)
            installedNew = true
            if movedCurrent { try fm.removeItem(atPath: rollback) }
        } catch {
            if installedNew { try? fm.removeItem(atPath: a.appPath) }
            if movedCurrent, fm.fileExists(atPath: rollback) {
                try? fm.moveItem(atPath: rollback, toPath: a.appPath)
            }
            try? fm.removeItem(atPath: temporary)
            throw error
        }
    }

    private func bundleIdentifier(_ app: String) -> String? {
        NSDictionary(contentsOfFile: app + "/Contents/Info.plist")?["CFBundleIdentifier"] as? String
    }

    private func validateAppPath(_ a: Account) throws {
        if a.dataDir == nil {
            guard a.appPath == Paths.sourceApp else { throw AppError(message: "The original Claude app has moved or is missing. Reopen Claude Multi Account after placing Claude in Applications.") }
        } else {
            guard AccountFiles.ownsCopy(a) else {
                throw AppError(message: "This copy is outside the managed account folder.")
            }
            if let dataDir = a.dataDir, FileManager.default.fileExists(atPath: dataDir) {
                var isDirectory: ObjCBool = false
                let isSymlink = (try? FileManager.default.destinationOfSymbolicLink(atPath: dataDir)) != nil
                guard FileManager.default.fileExists(atPath: dataDir, isDirectory: &isDirectory),
                      isDirectory.boolValue, !isSymlink else {
                    throw AppError(message: "The account data path is not a safe directory.")
                }
            }
        }
    }

    /// Makes sure the account has a copy; refreshes it when behind (never downgrades, never while running).
    func ensureCopy(_ a: Account) async throws {
        try validateAppPath(a)
        guard let dataDirectory = a.dataDir else { return }

        // Re-read process state before cloning/replacing an app bundle. The UI's last
        // displayed running map is not fresh enough to authorize filesystem changes.
        let snapshot = try processes()
        refresh(using: snapshot)
        guard !processInspectionUnavailable else {
            throw AppError(message: processInspectionWarning ?? "Claude process state is unavailable. Quit Claude and retry.")
        }
        if let conflicting = snapshot.first(where: {
            ProcessInspector.mayBeUsingProfile($0, dataDirectory: dataDirectory)
        }), pid(of: a, in: snapshot) == nil {
            throw AppError(message: "\(a.name) is already using its profile through another Claude process (PID \(conflicting.pid)). Quit that process before preparing this app copy.")
        }
        if pid(of: a, in: snapshot) != nil {
            log("refresh skipped: \(a.name) running")
            return
        }

        guard let src = Paths.sourceApp else { throw AppError(message: "Claude.app was not found in Applications.") }
        guard FileManager.default.fileExists(atPath: a.appPath) else {
            log("clone for \(a.name)")
            return try await clone(a)
        }
        guard let currentVersion = bundleVersion(a.appPath),
              let sourceVersion = bundleVersion(src),
              sourceVersion.compare(currentVersion, options: .numeric) == .orderedDescending else { return }
        log("refresh \(a.name): \(currentVersion) -> \(sourceVersion)")
        try await clone(a)
    }

    // MARK: starting accounts

    func start(_ a: Account, allowReservedOperation: Bool = false) async throws {
        guard !startupRecoveryInProgress else {
            throw AppError(message: "The app is checking for interrupted file operations. Try again when startup recovery finishes.")
        }
        guard allowReservedOperation || profileOperations[a.name] == nil else {
            throw AppError(message: "\(a.name) already has an operation in progress. Wait for it to finish before starting this profile.")
        }
        let snapshot = try processes()
        refresh(using: snapshot)
        guard !processInspectionUnavailable else {
            throw AppError(message: processInspectionWarning ?? "Claude process state is unavailable. Quit Claude and retry.")
        }

        if let existingPID = pid(of: a, in: snapshot) {
            try validateAppPath(a)
            try activateExistingAccount(a, pid: existingPID)
            return
        }

        let targetDirectory = a.dataDir ?? (Paths.appSupport + "/Claude")
        if let conflicting = snapshot.first(where: { ProcessInspector.mayBeUsingProfile($0, dataDirectory: targetDirectory) }) {
            throw AppError(message: "\(a.name) may already be using its data folder (PID \(conflicting.pid)), or its launch arguments cannot be verified. Quit that Claude process before starting this profile.")
        }

        try await ensureCopy(a)

        // The profile may have started while the app copy was being prepared.
        let finalSnapshot = try processes()
        refresh(using: finalSnapshot)
        guard !processInspectionUnavailable else {
            throw AppError(message: processInspectionWarning ?? "Claude process state is unavailable. Quit Claude and retry.")
        }
        if let conflicting = finalSnapshot.first(where: {
            ProcessInspector.mayBeUsingProfile($0, dataDirectory: targetDirectory)
        }) {
            if let existingPID = pid(of: a, in: finalSnapshot) {
                try activateExistingAccount(a, pid: existingPID)
                return
            }
            throw AppError(message: "\(a.name) started through another Claude launcher while this profile was being prepared (PID \(conflicting.pid)). Quit that process and retry.")
        }

        log("start \(a.name)")
        let result: (status: Int32, out: String)
        if let dd = a.dataDir {
            result = run("/usr/bin/open", ["-n", "-a", a.appPath, "--args", "--user-data-dir=" + dd])
        } else {
            result = run("/usr/bin/open", ["-a", a.appPath])
        }
        guard result.status == 0 else { throw AppError(message: "macOS could not start \(a.name).") }
    }

    private func activateExistingAccount(_ account: Account, pid: Int) throws {
        guard let application = NSRunningApplication(processIdentifier: pid_t(pid)),
              !application.isTerminated else {
            throw AppError(message: "\(account.name) stopped before it could be focused. Start it again to avoid opening the wrong profile.")
        }
        _ = application.activate(options: [])
    }

    func startReportingErrors(_ a: Account) {
        guard profileOperations[a.name] == nil else { return }
        profileOperations[a.name] = "Starting…"
        Task { @MainActor in
            defer { self.profileOperations.removeValue(forKey: a.name) }
            do { try await self.start(a, allowReservedOperation: true) }
            catch { self.error = error.localizedDescription }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            self.refresh()
        }
    }

    /// Dispatch pending callbacks in FIFO order. URLs remain in memory only.
    private func enqueueCallback(_ url: URL) {
        switch callbackQueue.enqueue(url, now: Date(), preservingFirst: callbackAwaitingConfirmationFor != nil) {
        case .added, .duplicate, .notClaudeURL: break
        case .full:
            error = "Too many sign-in links arrived. Finish or cancel a pending link first."
        }
    }

    private func expirePendingCallbacks() {
        guard !callbackDeliveryInProgress, callbackAwaitingConfirmationFor == nil else { return }
        callbackQueue.expire(now: Date())
    }

    func cancelPendingLink() {
        guard !callbackDeliveryInProgress else { return }
        callbackQueue.removeFirst()
        callbackAwaitingConfirmationFor = nil
    }

    func confirmCallbackCompleted() {
        guard callbackAwaitingConfirmationFor != nil, !callbackDeliveryInProgress else { return }
        callbackQueue.removeFirst()
        callbackAwaitingConfirmationFor = nil
        expirePendingCallbacks()
    }

    func retryCallbackDelivery() {
        guard callbackAwaitingConfirmationFor != nil, !callbackDeliveryInProgress else { return }
        callbackAwaitingConfirmationFor = nil
    }

    func openPendingLink(in account: Account) {
        guard !callbackDeliveryInProgress, callbackAwaitingConfirmationFor == nil,
              profileOperations[account.name] == nil,
              let callback = callbackQueue.items.first else { return }
        callbackDeliveryInProgress = true
        profileOperations[account.name] = "Opening sign-in…"
        Task { @MainActor in
            defer {
                self.profileOperations.removeValue(forKey: account.name)
                self.callbackDeliveryInProgress = false
            }
            let delivered = await deliver(callback.url, to: account)
            if delivered { callbackAwaitingConfirmationFor = account.name }
        }
    }

    /// True means macOS accepted a direct PID-targeted Apple Event; it does not prove OAuth completed.
    func deliver(_ url: URL, to account: Account) async -> Bool {
        do {
            if try pidNow(account) == nil {
                try await start(account, allowReservedOperation: true)
                var foundPID: Int?
                for _ in 0..<60 {
                    foundPID = try pidNow(account)
                    if foundPID != nil { break }
                    try await Task.sleep(nanoseconds: 500_000_000)
                }
                guard foundPID != nil else { throw AppError(message: "\(account.name) did not start with its expected profile.") }
                try await Task.sleep(nanoseconds: 2_000_000_000)
            }
            try validateAppPath(account)
            guard let targetPID = try pidNow(account) else {
                throw AppError(message: "\(account.name) is no longer running with its expected profile.")
            }
            log("deliver to \(account.name)")
            do {
                let expectedExecutable = account.appPath + "/Contents/MacOS/Claude"
                let expectedDataDirectory = ProfileBackup.dataDirectory(for: account)
                try await Task.detached(priority: .userInitiated) {
                    let latestProcesses = try ProcessInspector.claudeProcesses()
                    guard latestProcesses.contains(where: {
                        ProcessInspector.matchesProfile(
                            $0,
                            pid: targetPID,
                            executablePath: expectedExecutable,
                            dataDirectory: expectedDataDirectory
                        )
                    }) else {
                        throw AppError(message: "The selected Claude process changed before the sign-in link could be sent. Choose the account again and retry.")
                    }
                    try ClaudeAppleEventDispatcher.send(url, to: pid_t(targetPID))
                }.value
                _ = NSRunningApplication(processIdentifier: pid_t(targetPID))?.activate(options: [])
            } catch let error as AppError {
                throw error
            } catch let error as ProcessInspectionError {
                throw AppError(message: error.localizedDescription)
            } catch {
                throw AppError(message: "macOS could not send the sign-in link directly to \(account.name). Allow Claude Multi Account to control Claude in System Settings → Privacy & Security → Automation, then retry.")
            }
            refresh()
            return true
        } catch {
            self.error = error.localizedDescription
            refresh()
            return false
        }
    }

    private func pidNow(_ account: Account) throws -> Int? {
        let snapshot = try processes()
        refresh(using: snapshot)
        return pid(of: account, in: snapshot)
    }

    private func profileIsRunning(_ account: Account) throws -> Bool {
        let directory = ProfileBackup.dataDirectory(for: account)
        let snapshot = try processes()
        let executable = account.appPath + "/Contents/MacOS/Claude"
        return snapshot.contains {
            ProcessInspector.hasMisconfiguredProfileArgument(
                $0, executablePath: executable, dataDirectory: directory
            ) || ProcessInspector.mayBeUsingProfile($0, dataDirectory: directory)
        }
    }

    func exportBackupRecoveryKey() {
        let warning = NSAlert()
        warning.messageText = "Export the profile backup recovery key?"
        warning.informativeText = "Create at least one encrypted profile backup on this Mac first. This exports the exact key already used by that backup. Anyone with this key and a Claude profile backup can decrypt the profile, including local session data. Store the key in a private location separate from the backup."
        warning.addButton(withTitle: "Export recovery key")
        warning.addButton(withTitle: "Cancel")
        guard warning.runModal() == .alertFirstButtonReturn else { return }

        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Claude-Multi-Account-Recovery.cmakey"
        panel.allowedContentTypes = [UTType(filenameExtension: "cmakey") ?? .data]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        do { try ProfileBackup.exportRecoveryKey(to: destination) }
        catch { self.error = error.localizedDescription }
    }

    func importBackupRecoveryKey() {
        let warning = NSAlert()
        warning.messageText = "Import a profile backup recovery key?"
        warning.informativeText = "Use this on a Mac that does not already have a Claude Multi Account backup key. An existing key is never replaced because replacing it could make earlier backups unrecoverable."
        warning.addButton(withTitle: "Choose recovery key")
        warning.addButton(withTitle: "Cancel")
        guard warning.runModal() == .alertFirstButtonReturn else { return }

        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "cmakey") ?? .data]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let source = panel.url else { return }
        do { try ProfileBackup.importRecoveryKey(from: source) }
        catch { self.error = error.localizedDescription }
    }

    func backupProfile(_ account: Account) {
        guard !startupRecoveryInProgress else { error = "Startup recovery is still running. Try again in a moment."; return }
        guard profileOperations.isEmpty else {
            error = "Another profile operation is already running. Wait for it to finish first."
            return
        }
        do {
            guard try !profileIsRunning(account) else {
                error = "Quit \(account.name) before backing up its profile."
                return
            }
        } catch { self.error = error.localizedDescription; return }

        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Claude-\(account.name)-backup.cmabackup"
        panel.allowedContentTypes = [UTType(filenameExtension: "cmabackup") ?? .data]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let destination = panel.url else { return }

        let key = account.name
        let profileDirectory = ProfileBackup.dataDirectory(for: account)
        profileOperations[key] = "Backing up…"
        Task { @MainActor in
            defer { self.profileOperations.removeValue(forKey: key) }
            do {
                try await Task.detached(priority: .utility) {
                    try ProfileBackup.createBackup(
                        profileDirectory: profileDirectory,
                        account: account,
                        destination: destination
                    )
                }.value
            } catch { self.error = error.localizedDescription }
            self.refresh()
        }
    }
    func restoreProfile(_ account: Account) {
        guard !startupRecoveryInProgress else { error = "Startup recovery is still running. Try again in a moment."; return }
        guard profileOperations.isEmpty else {
            error = "Another profile operation is already running. Wait for it to finish first."
            return
        }
        do {
            guard try !profileIsRunning(account) else {
                error = "Quit \(account.name) before restoring its profile."
                return
            }
        } catch { self.error = error.localizedDescription; return }
        let confirmation = NSAlert()
        confirmation.messageText = "Restore \(account.name)'s Claude profile?"
        confirmation.informativeText = "The current profile folder will be moved to a separate rollback folder. Restore is allowed only while Claude is stopped."
        confirmation.addButton(withTitle: "Continue")
        confirmation.addButton(withTitle: "Cancel")
        guard confirmation.runModal() == .alertFirstButtonReturn else { return }

        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "cmabackup") ?? .data]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let source = panel.url else { return }

        let key = account.name
        let profileDirectory = ProfileBackup.dataDirectory(for: account)
        profileOperations[key] = "Restoring…"
        Task { @MainActor in
            defer { self.profileOperations.removeValue(forKey: key) }
            do {
                try await Task.detached(priority: .utility) {
                    try ProfileBackup.restoreBackup(
                        from: source,
                        profileDirectory: profileDirectory,
                        account: account
                    )
                }.value
            } catch { self.error = error.localizedDescription }
            self.refresh()
        }
    }
    // MARK: accounts

    private func accountsForNew(_ name: String) -> Account {
        Account(name: name, dataDir: Paths.appSupport + "/Claude-" + name, appPath: Paths.apps + "/" + name + "/Claude.app")
    }

    /// Data folders of earlier "one --user-data-dir per account" setups (~/Library/Application Support/Claude-<name>)
    /// that are not registered yet. Only folder names are looked at, never their contents.
    func importable() -> [(name: String, dir: String)] {
        let known = Set(accounts.compactMap(\.dataDir))
        let names = (try? FileManager.default.contentsOfDirectory(atPath: Paths.importScanDir)) ?? []
        // "Claude-3p" belongs to Claude's own third-party mode, not to an account
        let ignored = Set(UserDefaults.standard.stringArray(forKey: "ignoredImports") ?? []).union(["Claude-3p"])
        return names.sorted().compactMap { n in
            guard n.hasPrefix("Claude-"), !ignored.contains(n) else { return nil }
            let name = String(n.dropFirst("Claude-".count)), dir = Paths.importScanDir + "/" + n
            var isDirectory: ObjCBool = false
            let isSymlink = (try? FileManager.default.destinationOfSymbolicLink(atPath: dir)) != nil
            guard Registry.validName(name), !known.contains(dir), !isSymlink,
                  FileManager.default.fileExists(atPath: dir, isDirectory: &isDirectory), isDirectory.boolValue,
                  !accounts.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else { return nil }
            return (name, dir)
        }
    }

    func dismissImport(dir: String) {
        let n = (dir as NSString).lastPathComponent
        UserDefaults.standard.set((UserDefaults.standard.stringArray(forKey: "ignoredImports") ?? []) + [n], forKey: "ignoredImports")
        objectWillChange.send()
    }

    /// Registers an existing data folder as an account (its own copy of Claude.app, the sign-in stays where it is).
    func addImported(name: String, dir: String) {
        guard !startupRecoveryInProgress else { error = "Startup recovery is still running. Try again in a moment."; return }
        let expected = URL(fileURLWithPath: Paths.importScanDir, isDirectory: true)
            .appendingPathComponent("Claude-" + name).standardizedFileURL.path
        let candidate = URL(fileURLWithPath: dir, isDirectory: true).standardizedFileURL.path
        var isDirectory: ObjCBool = false
        let isSymlink = (try? FileManager.default.destinationOfSymbolicLink(atPath: candidate)) != nil
        guard Registry.validName(name), candidate == expected, !isSymlink,
              FileManager.default.fileExists(atPath: candidate, isDirectory: &isDirectory), isDirectory.boolValue else {
            error = "That existing profile folder is not safe to import."
            return
        }
        guard profileOperations[name] == nil else { return }
        let a = Account(name: name, dataDir: candidate, appPath: Paths.apps + "/" + name + "/Claude.app")
        profileOperations[name] = "Importing…"
        Task { @MainActor in
            defer { self.profileOperations.removeValue(forKey: name) }
            do { try await self.ensureCopy(a) }
            catch { self.error = error.localizedDescription; return }
            self.accounts.append(a); Registry.save(self.accounts); log("imported \(name)")
            self.makeLauncher(a)
        }
    }
    /// First account of a fresh setup: the user's existing Claude login (default data folder, original app).
    func addExistingLogin(named name: String) {
        guard !startupRecoveryInProgress else { error = "Startup recovery is still running. Try again in a moment."; return }
        guard let src = Paths.sourceApp else { error = "Claude.app was not found in /Applications."; return }
        guard Registry.validName(name), !accounts.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else { error = "Pick a different name (letters, digits, - and _)."; return }
        accounts.append(Account(name: name, dataDir: nil, appPath: src))
        Registry.save(accounts); log("added \(name) (default login)")
    }

    func add(named name: String) {
        guard !startupRecoveryInProgress else { error = "Startup recovery is still running. Try again in a moment."; return }
        guard Registry.validName(name) else { error = "Names may use letters, digits, - and _ (max 31)."; return }
        guard !accounts.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else { error = "'\(name)' already exists."; return }
        guard profileOperations[name] == nil else { return }
        let a = accountsForNew(name)
        profileOperations[name] = "Preparing…"
        Task { @MainActor in
            defer { self.profileOperations.removeValue(forKey: name) }
            do { try await self.ensureCopy(a) }
            catch { self.error = error.localizedDescription; return }
            self.accounts.append(a); Registry.save(self.accounts); log("added \(name)")
            self.makeLauncher(a)
        }
    }
    /// Removes the account entry, its copy of Claude.app and its launcher. The data folder (the sign-in) is kept.
    func remove(_ account: Account) {
        guard !startupRecoveryInProgress else { error = "Startup recovery is still running. Try again in a moment."; return }
        guard profileOperations[account.name] == nil else {
            error = "Wait for the current operation on \(account.name) to finish before removing it."
            return
        }
        guard callbackAwaitingConfirmationFor != account.name else {
            error = "Finish or discard the pending sign-in for \(account.name) before removing it."
            return
        }
        let snapshot: [ClaudeProcess]
        do { snapshot = try processes() }
        catch { self.error = error.localizedDescription; return }
        refresh(using: snapshot)
        guard !processInspectionUnavailable else {
            error = processInspectionWarning ?? "Claude process state is unavailable. Quit Claude and retry."
            return
        }

        let directory = ProfileBackup.dataDirectory(for: account)
        if snapshot.contains(where: { ProcessInspector.mayBeUsingProfile($0, dataDirectory: directory) }) {
            error = "Quit \(account.name) before removing its app copy. The process check found a possible profile conflict."
            return
        }
        let hasAlias = accounts.contains {
            $0.name != account.name && $0.name.caseInsensitiveCompare(account.name) == .orderedSame
        }
        profileOperations[account.name] = "Removing…"
        Task { @MainActor in
            defer { self.profileOperations.removeValue(forKey: account.name) }
            do {
                if !hasAlias {
                    try await Task.detached(priority: .utility) {
                        // Recheck immediately before deleting the bundle; the first snapshot
                        // may be stale after the UI confirmation and menu interaction.
                        let latest = try ProcessInspector.claudeProcesses()
                        let executable = account.appPath + "/Contents/MacOS/Claude"
                        guard !latest.contains(where: {
                            ProcessInspector.hasMisconfiguredProfileArgument(
                                $0, executablePath: executable, dataDirectory: directory
                            ) || ProcessInspector.mayBeUsingProfile($0, dataDirectory: directory)
                        }) else {
                            throw AppError(message: "A Claude process started or lost its profile arguments while removal was being prepared. The app copy was left untouched.")
                        }
                        try AccountFiles.remove(account)
                    }.value
                }
                self.accounts.removeAll { $0.name == account.name }
                Registry.save(self.accounts)
                log("removed \(account.name)")
            } catch {
                self.error = error.localizedDescription
            }
            self.refresh()
        }
    }
    // MARK: launchers (~/Applications/Claude Multi Account/Claude <name>.app, open claudeaccounts://launch/<name>)

    func launcherPath(_ a: Account) -> String { Paths.launchers + "/Claude \(a.name).app" }
    func hasLauncher(_ a: Account) -> Bool { FileManager.default.fileExists(atPath: launcherPath(a)) }

    func makeLauncher(_ a: Account) {
        guard AccountFiles.canManageLauncher(a) else {
            error = "The launcher folder is not safe to modify."
            return
        }

        let destination = launcherPath(a)
        let parent = (destination as NSString).deletingLastPathComponent
        let staging = parent + "/.Claude-\(a.name)-\(UUID().uuidString).new.app"
        let rollback = parent + "/.Claude-\(a.name)-\(UUID().uuidString).previous.app"
        let fm = FileManager.default
        var movedOld = false
        var installedNew = false

        do {
            // Build and sign the replacement completely before disturbing the working launcher.
            try fm.createDirectory(atPath: staging + "/Contents/MacOS", withIntermediateDirectories: true)
            try fm.createDirectory(atPath: staging + "/Contents/Resources", withIntermediateDirectories: true)
            let script = staging + "/Contents/MacOS/launch"
            try "#!/bin/sh\nexec /usr/bin/open \"claudeaccounts://launch/\(a.name)\"\n"
                .write(toFile: script, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)
            let info: [String: Any] = [
                "CFBundleIdentifier": "app.claude.multimanager.account.\(a.name)",
                "CFBundleName": "Claude \(a.name)",
                "app.claude.multimanager.managed": true,
                "CFBundleExecutable": "launch",
                "CFBundlePackageType": "APPL",
                "CFBundleIconFile": "AppIcon",
                "CFBundleVersion": "1",
                "CFBundleShortVersionString": "1",
                "LSUIElement": true
            ]
            try (info as NSDictionary).write(to: URL(fileURLWithPath: staging + "/Contents/Info.plist"))
            if let source = Paths.sourceApp,
               let iconName = (NSDictionary(contentsOfFile: source + "/Contents/Info.plist")?["CFBundleIconFile"] as? String) {
                let base = source + "/Contents/Resources/" + (iconName.hasSuffix(".icns") ? iconName : iconName + ".icns")
                _ = writeBadgedIcon(base: base, to: staging + "/Contents/Resources/AppIcon.icns",
                                   letter: a.name, rgb: badgeColorHex(a.name))
            }

            let sign = run("/usr/bin/codesign", ["--force", "--sign", "-", staging])
            guard sign.status == 0 else { throw AppError(message: "macOS could not sign the new account launcher.") }
            let verify = run("/usr/bin/codesign", ["--verify", "--deep", "--strict", staging])
            guard verify.status == 0 else { throw AppError(message: "The new account launcher did not pass signature verification.") }

            // Revalidate ownership immediately before any move. A foreign or redirected path is untouched.
            guard AccountFiles.canManageLauncher(a) else {
                throw AppError(message: "The launcher destination changed while the replacement was being prepared.")
            }
            if fm.fileExists(atPath: destination) {
                guard AccountFiles.isManagedLauncher(a) else {
                    throw AppError(message: "A launcher already exists at this path but is not owned by this app. It was left untouched.")
                }
                try fm.moveItem(atPath: destination, toPath: rollback)
                movedOld = true
            }
            try fm.moveItem(atPath: staging, toPath: destination)
            installedNew = true
            if movedOld {
                do { try fm.removeItem(atPath: rollback) }
                catch { log("kept rollback launcher for \(a.name)") }
            }
            try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: destination)
            objectWillChange.send()
        } catch {
            if installedNew { try? fm.removeItem(atPath: destination) }
            if movedOld, fm.fileExists(atPath: rollback) {
                try? fm.moveItem(atPath: rollback, toPath: destination)
            }
            try? fm.removeItem(atPath: staging)
            self.error = "Could not create the launcher: \(error.localizedDescription)"
        }
    }

    // MARK: claude:// link handling

    func currentHandler() -> String {
        LSCopyDefaultHandlerForURLScheme("claude" as CFString)?.takeRetainedValue() as String? ?? ""
    }

    /// Router on: this app owns claude:// and a small LaunchAgent re-claims it after Claude's startup re-registration.
    func setRouting(_ on: Bool) {
        let uid = String(getuid())
        let fm = FileManager.default
        retireLegacyAgent(uid)
        if on {
            guard let exe = Bundle.main.executablePath else {
                error = "Could not locate the manager app executable."
                return
            }
            let previousHandler = currentHandler()
            if UserDefaults.standard.string(forKey: "previousClaudeURLHandler") == nil,
               previousHandler != selfID, !previousHandler.isEmpty {
                UserDefaults.standard.set(previousHandler, forKey: "previousClaudeURLHandler")
            }
            let plist: [String: Any] = [
                "Label": Paths.agentLabel, "ProgramArguments": [exe, "--claim"],
                "WatchPaths": [Paths.launchServicesPrefs], "ThrottleInterval": 5]
            do {
                try fm.createDirectory(atPath: (Paths.agentPlist as NSString).deletingLastPathComponent,
                                       withIntermediateDirectories: true,
                                       attributes: [.posixPermissions: 0o700])
                guard (plist as NSDictionary).write(toFile: Paths.agentPlist, atomically: true) else {
                    throw AppError(message: "Could not write the URL routing LaunchAgent.")
                }
                try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Paths.agentPlist)
                LSRegisterURL(Bundle.main.bundleURL as CFURL, true)
                let status = LSSetDefaultHandlerForURLScheme("claude" as CFString, selfID as CFString)
                guard status == noErr else {
                    try? fm.removeItem(atPath: Paths.agentPlist)
                    throw AppError(message: "macOS rejected the callback handler registration (\(status)).")
                }
                _ = run("/bin/launchctl", ["bootout", "gui/\(uid)/\(Paths.agentLabel)"])
                let loaded = run("/bin/launchctl", ["bootstrap", "gui/\(uid)", Paths.agentPlist])
                guard loaded.status == 0 else {
                    let restore = UserDefaults.standard.string(forKey: "previousClaudeURLHandler") ?? Paths.claudeBundleID
                    _ = LSSetDefaultHandlerForURLScheme("claude" as CFString, restore as CFString)
                    try? fm.removeItem(atPath: Paths.agentPlist)
                    throw AppError(message: "macOS could not activate the URL routing LaunchAgent.")
                }
                log("routing on")
            } catch {
                self.error = error.localizedDescription
            }
        } else {
            _ = run("/bin/launchctl", ["bootout", "gui/\(uid)/\(Paths.agentLabel)"])
            try? fm.removeItem(atPath: Paths.agentPlist)
            let restore = UserDefaults.standard.string(forKey: "previousClaudeURLHandler") ?? Paths.claudeBundleID
            let status = LSSetDefaultHandlerForURLScheme("claude" as CFString, restore as CFString)
            if status == noErr {
                UserDefaults.standard.removeObject(forKey: "previousClaudeURLHandler")
                log("routing off")
            } else {
                error = "macOS could not restore the previous callback handler (\(status))."
            }
        }
        refresh()
    }

    /// The first version of this tool (shell script + router applet) had its own re-claim agent; never run both.
    private func retireLegacyAgent(_ uid: String) {
        let label = "dev.yannik.claude-link-claim"
        let plist = Paths.home + "/Library/LaunchAgents/" + label + ".plist"
        guard FileManager.default.fileExists(atPath: plist) else { return }
        run("/bin/launchctl", ["bootout", "gui/\(uid)/\(label)"])
        try? FileManager.default.removeItem(atPath: plist)
        log("retired legacy agent")
    }

    /// The agent re-points the existing plist when the app was moved, so it never runs a stale path.
    func healAgentPath() {
        guard let d = NSDictionary(contentsOfFile: Paths.agentPlist), let exe = Bundle.main.executablePath,
              (d["ProgramArguments"] as? [String])?.first != exe else { return }
        setRouting(true)
    }

    // MARK: "which account?" chooser for claude:// links (shown inside the main window, see ContentView)

    func route(_ url: URL) {
        guard url.scheme?.lowercased() == "claude" else { return }
        guard !accounts.isEmpty else { error = "Add an account first."; showMainWindow(); return }
        log("link received")
        enqueueCallback(url)
        showMainWindow()
    }

    private func showMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        for w in NSApp.windows where w.canBecomeMain {
            if w.isMiniaturized { w.deminiaturize(nil) }
            w.makeKeyAndOrderFront(nil)
        }
    }
}
