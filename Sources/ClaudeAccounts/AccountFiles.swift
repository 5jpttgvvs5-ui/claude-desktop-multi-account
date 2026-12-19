import Foundation

/// Derive deletion and recovery targets from validated paths and project-owned markers.
enum AccountFiles {
    private static func isLink(_ path: String) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) != nil
    }

    private static func isDirectory(_ path: String) -> Bool {
        guard !isLink(path),
              let attributes = try? FileManager.default.attributesOfItem(atPath: path) else { return false }
        return (attributes[.type] as? FileAttributeType) == .typeDirectory
    }

    private static func isClaudeBundle(at app: String) -> Bool {
        guard ![app, app + "/Contents", app + "/Contents/Info.plist"].contains(where: isLink),
              isDirectory(app),
              let info = NSDictionary(contentsOfFile: app + "/Contents/Info.plist") as? [String: Any] else { return false }
        return info["CFBundleIdentifier"] as? String == Paths.claudeBundleID
    }

    static func ownsCopy(_ account: Account, root: String = Paths.root) -> Bool {
        let apps = root + "/apps"
        let directory = apps + "/" + account.name
        let app = directory + "/Claude.app"
        guard account.dataDir != nil, Registry.validName(account.name),
              account.appPath == app,
              ![root, apps, directory, app, app + "/Contents", app + "/Contents/Info.plist"].contains(where: isLink) else {
            return false
        }
        // A not-yet-created bundle is a safe managed destination; an existing bundle must identify as Claude.
        guard FileManager.default.fileExists(atPath: app) else { return true }
        return isClaudeBundle(at: app)
    }

    private static func isManagedLauncherAt(_ account: Account, app: String) -> Bool {
        guard Registry.validName(account.name) else { return false }
        let contents = app + "/Contents"
        let infoPath = contents + "/Info.plist"
        let executable = contents + "/MacOS/launch"
        guard ![app, contents, infoPath, executable].contains(where: isLink),
              isDirectory(app),
              let info = NSDictionary(contentsOfFile: infoPath) as? [String: Any],
              info["CFBundleIdentifier"] as? String == "app.claude.multimanager.account.\(account.name)",
              info["app.claude.multimanager.managed"] as? Bool == true,
              info["CFBundleExecutable"] as? String == "launch",
              let script = try? String(contentsOfFile: executable, encoding: .utf8),
              script == "#!/bin/sh\nexec /usr/bin/open \"claudeaccounts://launch/\(account.name)\"\n" else { return false }
        return true
    }

    static func isManagedLauncher(_ account: Account, launchers: String = Paths.launchers) -> Bool {
        isManagedLauncherAt(account, app: launchers + "/Claude " + account.name + ".app")
    }

    static func canManageLauncher(_ account: Account, launchers: String = Paths.launchers) -> Bool {
        guard Registry.validName(account.name),
              !isLink((launchers as NSString).deletingLastPathComponent),
              !isLink(launchers) else { return false }
        let app = launchers + "/Claude " + account.name + ".app"
        // Explicitly reject dangling links too; fileExists follows a dangling link and returns false.
        guard !isLink(app) else { return false }
        return !FileManager.default.fileExists(atPath: app) || isManagedLauncherAt(account, app: app)
    }

    private static func transactionCandidates(
        parent: String,
        prefix: String,
        suffix: String
    ) -> [String] {
        guard isDirectory(parent),
              let children = try? FileManager.default.contentsOfDirectory(atPath: parent) else { return [] }
        return children.compactMap { name in
            guard name.hasPrefix(prefix), name.hasSuffix(suffix) else { return nil }
            let start = name.index(name.startIndex, offsetBy: prefix.count)
            let end = name.index(name.endIndex, offsetBy: -suffix.count)
            guard start <= end, UUID(uuidString: String(name[start..<end])) != nil else { return nil }
            let path = parent + "/" + name
            return isDirectory(path) ? path : nil
        }
    }

    /// Recover app/launcher swaps interrupted between the old-item and new-item renames.
    /// Never replaces an occupied or unowned destination; ambiguous rollback sets are left untouched.
    static func recoverInterruptedChanges(
        for accounts: [Account],
        root: String = Paths.root,
        launchers: String = Paths.launchers,
        processes suppliedProcesses: [ClaudeProcess]? = nil
    ) -> [String] {
        let fm = FileManager.default
        guard !isLink(root), !isLink(root + "/apps"), !isLink(launchers) else {
            return ["App-copy and launcher recovery skipped because a managed parent path is redirected."]
        }
        let processSnapshot: [ClaudeProcess]
        if let suppliedProcesses {
            processSnapshot = suppliedProcesses
        } else {
            do { processSnapshot = try ProcessInspector.claudeProcesses() }
            catch { return ["App-copy recovery skipped because Claude process state is unavailable."] }
        }
        var messages: [String] = []
        var accountByName = Dictionary(uniqueKeysWithValues: accounts.filter { Registry.validName($0.name) }.map { ($0.name, $0) })
        let appsRoot = root + "/apps"
        if isDirectory(appsRoot), let folders = try? fm.contentsOfDirectory(atPath: appsRoot) {
            for name in folders where Registry.validName(name) && accountByName[name] == nil {
                accountByName[name] = Account(
                    name: name,
                    dataDir: Paths.appSupport + "/Claude-" + name,
                    appPath: appsRoot + "/" + name + "/Claude.app"
                )
            }
        }
        let recoveryAccounts = Array(accountByName.values)
        for account in recoveryAccounts where Registry.validName(account.name) && account.dataDir != nil {
            let parent = root + "/apps/" + account.name
            guard isDirectory(parent) else { continue }
            let destination = account.appPath
            if isLink(destination) {
                messages.append("App-copy recovery skipped for \(account.name): destination is a symbolic link.")
                continue
            }
            let previous = transactionCandidates(parent: parent, prefix: ".Claude-", suffix: ".previous")
                .filter { isClaudeBundle(at: $0) }
            let staging = transactionCandidates(parent: parent, prefix: ".Claude-", suffix: ".new")
            let profileDirectory = account.dataDir ?? (Paths.appSupport + "/Claude")
            let executablePaths = [destination] + previous + staging
            let processConflict = processSnapshot.contains { process in
                executablePaths.contains(where: { process.executablePath.hasPrefix($0 + "/Contents/") }) ||
                ProcessInspector.mayBeUsingProfile(process, dataDirectory: profileDirectory)
            }
            guard !processConflict else {
                messages.append("App-copy recovery skipped for \(account.name): a Claude process may still be using its app or profile.")
                continue
            }

            if !fm.fileExists(atPath: destination) {
                if previous.count == 1, let rollback = previous.first {
                    do {
                        try fm.moveItem(atPath: rollback, toPath: destination)
                        messages.append("Recovered the previous Claude app copy for \(account.name) after an interrupted replacement.")
                    } catch {
                        messages.append("Could not recover the previous Claude app copy for \(account.name); its rollback folder was preserved.")
                    }
                } else if previous.count > 1 {
                    messages.append("App-copy recovery skipped for \(account.name): multiple rollback copies need manual selection.")
                }
            } else if !isClaudeBundle(at: destination) {
                messages.append("App-copy recovery skipped for \(account.name): destination is not a verified Claude bundle.")
                continue
            }

            if isClaudeBundle(at: destination) {
                for rollback in previous where fm.fileExists(atPath: rollback) {
                    do { try fm.removeItem(atPath: rollback) }
                    catch { messages.append("Could not remove an obsolete Claude rollback copy for \(account.name).") }
                }
                for item in staging where isClaudeBundle(at: item) {
                    do { try fm.removeItem(atPath: item) }
                    catch { messages.append("Could not remove an abandoned Claude staging copy for \(account.name).") }
                }
            }
        }

        for account in recoveryAccounts where Registry.validName(account.name) {
            let destination = launchers + "/Claude " + account.name + ".app"
            let prefix = ".Claude-\(account.name)-"
            let previous = transactionCandidates(parent: launchers, prefix: prefix, suffix: ".previous.app")
                .filter { isManagedLauncherAt(account, app: $0) }
            let staging = transactionCandidates(parent: launchers, prefix: prefix, suffix: ".new.app")
            if isLink(destination) {
                messages.append("Launcher recovery skipped for \(account.name): destination is a symbolic link.")
                continue
            }
            if !fm.fileExists(atPath: destination) {
                if previous.count == 1, let rollback = previous.first {
                    do {
                        try fm.moveItem(atPath: rollback, toPath: destination)
                        messages.append("Recovered the previous launcher for \(account.name) after an interrupted replacement.")
                    } catch {
                        messages.append("Could not recover the previous launcher for \(account.name); its rollback folder was preserved.")
                    }
                } else if previous.count > 1 {
                    messages.append("Launcher recovery skipped for \(account.name): multiple rollback launchers need manual selection.")
                }
            } else if !isManagedLauncherAt(account, app: destination) {
                if !previous.isEmpty || !staging.isEmpty {
                    messages.append("Launcher recovery skipped for \(account.name): destination is not owned by this app.")
                }
                continue
            }
            if isManagedLauncherAt(account, app: destination) {
                for rollback in previous where fm.fileExists(atPath: rollback) {
                    do { try fm.removeItem(atPath: rollback) }
                    catch { messages.append("Could not remove an obsolete launcher rollback for \(account.name).") }
                }
                for item in staging where isManagedLauncherAt(account, app: item) {
                    do { try fm.removeItem(atPath: item) }
                    catch { messages.append("Could not remove an abandoned launcher staging bundle for \(account.name).") }
                }
            }
        }
        return messages
    }

    static func remove(_ account: Account, root: String = Paths.root, launchers: String = Paths.launchers) throws {
        if ownsCopy(account, root: root) {
            try removeIfPresent(account.appPath)
            _ = rmdir((account.appPath as NSString).deletingLastPathComponent)
        }
        if canManageLauncher(account, launchers: launchers),
           isManagedLauncher(account, launchers: launchers) {
            try removeIfPresent(launchers + "/Claude " + account.name + ".app")
        }
    }

    static func removeIfPresent(_ path: String) throws {
        do { try FileManager.default.removeItem(atPath: path) }
        catch let error as CocoaError where error.code == .fileNoSuchFile { }
    }
}