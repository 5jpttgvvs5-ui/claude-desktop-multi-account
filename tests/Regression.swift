import AppKit
import Carbon
import CoreServices
import Darwin
import Foundation

@main
struct Regression {
    static func main() throws {
        let fs = FileManager.default
        let root = Paths.root
        guard let temp = ProcessInfo.processInfo.environment["CLAUDE_MULTI_ACCOUNT_TEST_DIR"],
              root == temp + "/state" else { fatalError("Run tests/regression.sh") }
        let apps = root + "/apps"
        let launchers = temp + "/Applications/Claude Multi Account"
        let original = temp + "/Applications/Claude.app"
        let data = temp + "/data"
        let profile = Account(name: "work", dataDir: data, appPath: apps + "/work/Claude.app")
        let personal = Account(name: "personal", dataDir: nil, appPath: original)
        func mkdir(_ path: String) throws {
            try fs.createDirectory(atPath: path, withIntermediateDirectories: true)
        }
        func exists(_ path: String) -> Bool { fs.fileExists(atPath: path) }
        func remove(_ account: Account) throws {
            try AccountFiles.remove(account, root: root, launchers: launchers)
        }

        try mkdir(original)
        try mkdir(data)
        func makeManagedLauncher(_ path: String, _ name: String) throws {
            try mkdir(path + "/Contents/MacOS")
            let launchScript = "#!/bin/sh\nexec /usr/bin/open \"claudeaccounts://launch/\(name)\"\n"
            try launchScript.write(toFile: path + "/Contents/MacOS/launch", atomically: true, encoding: .utf8)
            let info: [String: Any] = [
                "CFBundleIdentifier": "app.claude.multimanager.account.\(name)",
                "app.claude.multimanager.managed": true,
                "CFBundleExecutable": "launch"
            ]
            try (info as NSDictionary).write(to: URL(fileURLWithPath: path + "/Contents/Info.plist"))
        }
        let personalLauncher = launchers + "/Claude personal.app"
        try makeManagedLauncher(personalLauncher, "personal")
        try remove(personal)
        precondition(exists(original) && !exists(personalLauncher))

        try mkdir(profile.appPath + "/Contents")
        let appInfo: [String: Any] = ["CFBundleIdentifier": Paths.claudeBundleID]
        try (appInfo as NSDictionary).write(to: URL(fileURLWithPath: profile.appPath + "/Contents/Info.plist"))
        precondition(AccountFiles.ownsCopy(profile, root: root))
        let notYetCloned = Account(name: "later", dataDir: data, appPath: apps + "/later/Claude.app")
        precondition(AccountFiles.ownsCopy(notYetCloned, root: root))
        try mkdir(apps + "/work/sibling")
        let workLauncher = launchers + "/Claude work.app"
        try makeManagedLauncher(workLauncher, "work")
        try remove(profile)
        precondition(!exists(profile.appPath) && !exists(workLauncher))
        precondition(exists(apps + "/work/sibling") && exists(data))

        let danglingLauncher = launchers + "/Claude dangling.app"
        let missingLauncherTarget = temp + "/missing-launcher-target"
        try fs.createSymbolicLink(atPath: danglingLauncher, withDestinationPath: missingLauncherTarget)
        precondition(!AccountFiles.canManageLauncher(
            Account(name: "dangling", dataDir: data, appPath: apps + "/dangling/Claude.app"),
            launchers: launchers
        ))

        let foreignLauncher = launchers + "/Claude foreign.app"
        try mkdir(foreignLauncher)
        try remove(Account(name: "foreign", dataDir: data, appPath: apps + "/foreign/Claude.app"))
        precondition(exists(foreignLauncher))
        try remove(profile)

        let external = temp + "/external"
        try mkdir(external + "/Claude.app")
        try remove(Account(name: "work", dataDir: data, appPath: external + "/Claude.app"))
        try fs.createSymbolicLink(atPath: apps + "/linked", withDestinationPath: external)
        try remove(Account(name: "linked", dataDir: data, appPath: apps + "/linked/Claude.app"))
        precondition(exists(external + "/Claude.app"))
        try mkdir(external + "/Claude work.app")
        let redirected = temp + "/Applications/redirected"
        try fs.createSymbolicLink(atPath: redirected, withDestinationPath: external)
        try AccountFiles.remove(profile, root: root, launchers: redirected)
        precondition(exists(external + "/Claude work.app"))

        precondition(!Registry.validName("../work") && !Registry.validName("work\n"))
        precondition(callbackPreview(URL(string: "claude://login/callback?code=secret-query#secret-fragment")!) == "claude://login/…")
        precondition(callbackPreview(URL(string: "claude://name:secret@login:123/opaque-secret?token=secret")!) == "claude://login/…")
        precondition(callbackPreview(URL(string: "https://example.com/callback?token=secret")!) == "External link")

        let spacedPath = "/Users/test/Claude Profiles/work account"
        precondition(ClaudeLaunchArguments.profileDirectory(in: ["Claude", "--user-data-dir=\(spacedPath)"]) == .value(spacedPath))
        precondition(ClaudeLaunchArguments.profileDirectory(in: ["Claude", "--user-data-dir", spacedPath]) == .value(spacedPath))
        precondition(ClaudeLaunchArguments.profileDirectory(in: ["Claude"]) == .missing)
        precondition(ClaudeLaunchArguments.profileDirectory(in: ["Claude", "--user-data-dir="]) == .invalid)
        precondition(ClaudeLaunchArguments.profileDirectory(in: ["Claude", "--user-data-dir=a", "--user-data-dir=b"]) == .invalid)

        let processLines = try ProcessInspector.parseProcessList(" 123 /Applications/Claude.app/Contents/MacOS/Claude\n 456 Claude Helper\n")
        precondition(processLines.count == 2 && processLines[0].pid == 123)
        do {
            _ = try ProcessInspector.parseProcessList(" ")
            preconditionFailure("An empty process listing was accepted as a successful query.")
        } catch { }
        do {
            _ = try ProcessInspector.parseProcessList("not-a-process-row")
            preconditionFailure("A malformed process listing was accepted.")
        } catch { }

        let syntheticMain = ClaudeProcess(pid: 123, executablePath: "/Applications/Claude.app/Contents/MacOS/Claude",
                                          arguments: ["Claude", "--user-data-dir=/Users/test/profile"])
        let syntheticUnknown = ClaudeProcess(pid: 124, executablePath: "/Applications/Claude.app/Contents/MacOS/Claude",
                                              arguments: nil)
        let syntheticHelper = ClaudeProcess(pid: 125, executablePath: "/Applications/Claude.app/Contents/MacOS/Claude",
                                             arguments: ["Claude", "--type=renderer"])
        precondition(ProcessInspector.mayBeUsingProfile(syntheticMain, dataDirectory: "/Users/test/profile"))
        precondition(!ProcessInspector.mayBeUsingProfile(syntheticMain, dataDirectory: "/Users/test/other"))
        precondition(ProcessInspector.mayBeUsingProfile(syntheticUnknown, dataDirectory: "/Users/test/other"))
        precondition(!ProcessInspector.mayBeUsingProfile(syntheticHelper, dataDirectory: "/Users/test/profile"))
        precondition(ProcessInspector.matchesProfile(
            syntheticMain,
            pid: 123,
            executablePath: "/Applications/Claude.app/Contents/MacOS/Claude",
            dataDirectory: "/Users/test/profile"
        ))
        precondition(!ProcessInspector.matchesProfile(
            syntheticMain,
            pid: 124,
            executablePath: "/Applications/Claude.app/Contents/MacOS/Claude",
            dataDirectory: "/Users/test/profile"
        ))
        let defaultProfilePath = Paths.appSupport + "/Claude"
        let syntheticDefaultExplicit = ClaudeProcess(
            pid: 127,
            executablePath: "/Applications/Claude.app/Contents/MacOS/Claude",
            arguments: ["Claude", "--user-data-dir=" + defaultProfilePath]
        )
        precondition(ProcessInspector.matchesProfile(
            syntheticDefaultExplicit,
            pid: 127,
            executablePath: "/Applications/Claude.app/Contents/MacOS/Claude",
            dataDirectory: defaultProfilePath
        ))
        let updatedWithoutProfile = ClaudeProcess(
            pid: 126,
            executablePath: "/Applications/Claude Accounts/work/Claude.app/Contents/MacOS/Claude",
            arguments: ["Claude"]
        )
        precondition(ProcessInspector.hasMisconfiguredProfileArgument(
            updatedWithoutProfile,
            executablePath: "/Applications/Claude Accounts/work/Claude.app/Contents/MacOS/Claude",
            dataDirectory: "/Users/test/Claude-work"
        ))
        precondition(!ProcessInspector.hasMisconfiguredProfileArgument(
            syntheticMain,
            executablePath: "/Applications/Claude.app/Contents/MacOS/Claude",
            dataDirectory: "/Users/test/profile"
        ))

        var queue = CallbackQueue(capacity: 2, lifetime: 60)
        let callbackA = URL(string: "claude://login/callback?code=first")!
        let callbackB = URL(string: "claude://login/callback?code=second")!
        let now = Date(timeIntervalSince1970: 100)
        precondition(queue.enqueue(callbackA, now: now) == .added)
        precondition(queue.enqueue(callbackA, now: now.addingTimeInterval(1)) == .duplicate)
        precondition(queue.enqueue(callbackB, now: now.addingTimeInterval(2)) == .added)
        precondition(queue.items.count == 2 && queue.items.first?.url == callbackA)
        precondition(queue.enqueue(URL(string: "https://example.com")!, now: now) == .notClaudeURL)
        precondition(queue.enqueue(URL(string: "claude://login/third")!, now: now) == .full)
        queue.removeFirst()
        precondition(queue.items.first?.url == callbackB)
        queue.expire(now: now.addingTimeInterval(100))
        precondition(queue.items.isEmpty)

        var confirmingQueue = CallbackQueue(capacity: 2, lifetime: 60)
        _ = confirmingQueue.enqueue(callbackA, now: now)
        _ = confirmingQueue.enqueue(callbackB, now: now)
        confirmingQueue.expire(now: now.addingTimeInterval(100), preservingFirst: true)
        precondition(confirmingQueue.items.count == 1 && confirmingQueue.items[0].url == callbackA)

        // Verify the standard GURL event is addressed to a kernel process ID,
        // not to an app bundle identifier that Launch Services could resolve elsewhere.
        let eventURL = URL(string: "claude://login/callback?code=synthetic")!
        let urlEvent = try ClaudeAppleEventDispatcher.makeURLAppleEvent(eventURL, processIdentifier: pid_t(getpid()))
        precondition(urlEvent.eventClass == AEEventClass(kInternetEventClass))
        precondition(urlEvent.eventID == AEEventID(kAEGetURL))
        precondition(urlEvent.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue == eventURL.absoluteString)
        precondition(urlEvent.attributeDescriptor(forKeyword: AEKeyword(keyAddressAttr))?.descriptorType == DescType(typeKernelProcessID))
        do {
            _ = try ClaudeAppleEventDispatcher.makeURLAppleEvent(URL(string: "https://example.com")!, processIdentifier: pid_t(getpid()))
            preconditionFailure("A non-Claude URL was accepted for direct callback dispatch.")
        } catch { }

        // Two queued callbacks must be independently addressable to two distinct PIDs.
        let callbackForA = URL(string: "claude://login/callback?code=synthetic-a")!
        let callbackForB = URL(string: "claude://login/callback?code=synthetic-b")!
        let eventForA = try ClaudeAppleEventDispatcher.makeURLAppleEvent(
            callbackForA, processIdentifier: pid_t(getpid())
        )
        let eventForB = try ClaudeAppleEventDispatcher.makeURLAppleEvent(
            callbackForB, processIdentifier: pid_t(getppid())
        )
        let targetForA = eventForA.attributeDescriptor(forKeyword: AEKeyword(keyAddressAttr))
        let targetForB = eventForB.attributeDescriptor(forKeyword: AEKeyword(keyAddressAttr))
        precondition(targetForA?.descriptorType == DescType(typeKernelProcessID))
        precondition(targetForB?.descriptorType == DescType(typeKernelProcessID))
        let expectedTargetA = NSAppleEventDescriptor(processIdentifier: pid_t(getpid()))
        let expectedTargetB = NSAppleEventDescriptor(processIdentifier: pid_t(getppid()))
        precondition(targetForA?.data == expectedTargetA.data,
                     "Callback A Apple Event did not encode the selected process identifier.")
        precondition(targetForB?.data == expectedTargetB.data,
                     "Callback B Apple Event did not encode the selected process identifier.")
        precondition(targetForA?.data != targetForB?.data,
                     "Two callback Apple Events unexpectedly target the same process.")
        precondition(eventForA.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue == callbackForA.absoluteString)
        precondition(eventForB.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue == callbackForB.absoluteString)

        // App-copy recovery restores the old bundle if a crash happened between renames.
        let recoveryAppParent = apps + "/work"
        let appRollback = recoveryAppParent + "/.Claude-" + UUID().uuidString + ".previous"
        let appStaging = recoveryAppParent + "/.Claude-" + UUID().uuidString + ".new"
        try mkdir(appRollback + "/Contents")
        try (appInfo as NSDictionary).write(to: URL(fileURLWithPath: appRollback + "/Contents/Info.plist"))
        try mkdir(appStaging + "/Contents")
        try (appInfo as NSDictionary).write(to: URL(fileURLWithPath: appStaging + "/Contents/Info.plist"))
        // The old work app was removed above; recovery must restore the valid rollback, then remove the verified stage.
        let recoveryLauncher = launchers + "/.Claude-work-" + UUID().uuidString + ".previous.app"
        let launcherStaging = launchers + "/.Claude-work-" + UUID().uuidString + ".new.app"
        try makeManagedLauncher(recoveryLauncher, "work")
        try makeManagedLauncher(launcherStaging, "work")
        let recoveredChanges = AccountFiles.recoverInterruptedChanges(
            for: [profile], root: root, launchers: launchers, processes: []
        )
        precondition(recoveredChanges.contains(where: { $0.contains("Recovered the previous Claude app copy") }))
        precondition(recoveredChanges.contains(where: { $0.contains("Recovered the previous launcher") }))
        precondition(AccountFiles.ownsCopy(profile, root: root))
        precondition(AccountFiles.isManagedLauncher(profile, launchers: launchers))
        precondition(!exists(appRollback) && !exists(appStaging))
        precondition(!exists(recoveryLauncher) && !exists(launcherStaging))

        // Restore recovery repairs a missing profile from one unambiguous previous folder.
        let restoreParent = temp + "/restore-recovery"
        let restoreTarget = restoreParent + "/Claude-work"
        let restoreRollback = restoreTarget + ".pre-restore-" + UUID().uuidString
        try mkdir(restoreParent)
        try mkdir(restoreRollback)
        try "recover-me".write(toFile: restoreRollback + "/marker.txt", atomically: true, encoding: .utf8)
        let restoreAccount = Account(name: "work", dataDir: restoreTarget, appPath: profile.appPath)
        let restoreMessages = ProfileBackup.recoverInterruptedRestores(
            accounts: [restoreAccount], profileParent: restoreParent, processes: []
        )
        precondition(restoreMessages.contains(where: { $0.contains("Recovered the previous work profile") }))
        precondition(exists(restoreTarget + "/marker.txt") && !exists(restoreRollback))

        // Orphaned scratch folders are removed only when their recorded owner PID has exited.
        let scratchTemp = temp + "/scratch-temp"
        let scratchProfiles = temp + "/scratch-profiles"
        try mkdir(scratchTemp); try mkdir(scratchProfiles)
        let orphanBackupScratch = scratchTemp + "/claude-multi-account-backup-" + UUID().uuidString
        let activeBackupScratch = scratchTemp + "/claude-multi-account-backup-" + UUID().uuidString
        let orphanRestoreScratch = scratchProfiles + "/.claude-restore-" + UUID().uuidString
        let unmarkedScratch = scratchTemp + "/claude-multi-account-backup-" + UUID().uuidString
        try mkdir(orphanBackupScratch); try mkdir(activeBackupScratch); try mkdir(orphanRestoreScratch); try mkdir(unmarkedScratch)
        try "2147483647".write(toFile: orphanBackupScratch + "/.cma-owner", atomically: true, encoding: .utf8)
        try "2147483647".write(toFile: orphanRestoreScratch + "/.cma-owner", atomically: true, encoding: .utf8)
        try String(getpid()).write(toFile: activeBackupScratch + "/.cma-owner", atomically: true, encoding: .utf8)
        // Unmarked directories are preserved because another manager instance may still be creating one.
        let cleanedScratch = ProfileBackup.cleanupOrphanedScratchDirectories(
            temporaryDirectory: URL(fileURLWithPath: scratchTemp),
            profileParent: scratchProfiles,
            currentPID: Int32(getpid())
        )
        precondition(cleanedScratch.contains(URL(fileURLWithPath: orphanBackupScratch).lastPathComponent))
        precondition(cleanedScratch.contains(URL(fileURLWithPath: orphanRestoreScratch).lastPathComponent))
        precondition(!exists(orphanBackupScratch) && !exists(orphanRestoreScratch))
        precondition(exists(activeBackupScratch) && exists(unmarkedScratch))

        let testKey = Data(repeating: 0x5a, count: 32)
        let recoveryDocument = try ProfileBackup.makeRecoveryKeyDocument(keyData: testKey)
        let privateFile = URL(fileURLWithPath: temp).appendingPathComponent("recovery.cmakey")
        try ProfileBackup.writePrivateFile(recoveryDocument, to: privateFile)
        let recoveryAttributes = try fs.attributesOfItem(atPath: privateFile.path)
        let recoveryMode = (recoveryAttributes[.posixPermissions] as? NSNumber)?.intValue ?? 0o777
        precondition((recoveryMode & 0o077) == 0)
        let decodedRecoveryKey = try ProfileBackup.parseRecoveryKeyDocument(Data(contentsOf: privateFile))
        precondition(decodedRecoveryKey == testKey)
        do {
            _ = try ProfileBackup.parseRecoveryKeyDocument(Data("not a recovery key".utf8))
            preconditionFailure("An invalid recovery-key document was accepted.")
        } catch { }
        // ZIP preflight must reject path traversal, symlinks, and expansion bombs before ditto extracts anything.
        func appendLE16(_ value: UInt16, to data: inout Data) {
            data.append(UInt8(value & 0xff))
            data.append(UInt8((value >> 8) & 0xff))
        }
        func appendLE32(_ value: UInt32, to data: inout Data) {
            appendLE16(UInt16(value & 0xffff), to: &data)
            appendLE16(UInt16((value >> 16) & 0xffff), to: &data)
        }
        func syntheticZip(name: String, expandedSize: UInt32 = 0, compressedSize: UInt32 = 0,
                          method: UInt16 = 0, unixMode: UInt16 = 0x41ed) -> Data {
            let filename = Data(name.utf8)
            let flags: UInt16 = 0x0800
            var local = Data()
            appendLE32(0x04034b50, to: &local)
            appendLE16(20, to: &local)
            appendLE16(flags, to: &local)
            appendLE16(method, to: &local)
            appendLE16(0, to: &local); appendLE16(0, to: &local)
            appendLE32(0, to: &local)
            appendLE32(compressedSize, to: &local)
            appendLE32(expandedSize, to: &local)
            appendLE16(UInt16(filename.count), to: &local)
            appendLE16(0, to: &local)
            local.append(filename)
            if compressedSize > 0 { local.append(Data(repeating: 0, count: Int(compressedSize))) }

            var central = Data()
            appendLE32(0x02014b50, to: &central)
            appendLE16((3 << 8) | 20, to: &central)
            appendLE16(20, to: &central)
            appendLE16(flags, to: &central)
            appendLE16(method, to: &central)
            appendLE16(0, to: &central); appendLE16(0, to: &central)
            appendLE32(0, to: &central)
            appendLE32(compressedSize, to: &central)
            appendLE32(expandedSize, to: &central)
            appendLE16(UInt16(filename.count), to: &central)
            appendLE16(0, to: &central); appendLE16(0, to: &central)
            appendLE16(0, to: &central)
            appendLE16(0, to: &central)
            appendLE32(UInt32(unixMode) << 16, to: &central)
            appendLE32(0, to: &central)
            central.append(filename)

            var archive = local
            let centralOffset = UInt32(archive.count)
            archive.append(central)
            var end = Data()
            appendLE32(0x06054b50, to: &end)
            appendLE16(0, to: &end); appendLE16(0, to: &end)
            appendLE16(1, to: &end); appendLE16(1, to: &end)
            appendLE32(UInt32(central.count), to: &end)
            appendLE32(centralOffset, to: &end)
            appendLE16(0, to: &end)
            archive.append(end)
            return archive
        }
        let validZip = syntheticZip(name: "Claude-work/", unixMode: 0x41ed)
        let validatedZipSize = try ProfileBackup.validateZipArchive(validZip, expectedRoot: "Claude-work")
        precondition(validatedZipSize == 0)
        // ditto may omit a separate ZIP entry for the kept parent directory.
        let childOnlyZip = syntheticZip(
            name: "Claude-work/Local State",
            expandedSize: 1,
            compressedSize: 1,
            method: 0,
            unixMode: 0x81a4
        )
        let childOnlyExpandedSize = try ProfileBackup.validateZipArchive(childOnlyZip, expectedRoot: "Claude-work")
        precondition(childOnlyExpandedSize == 1)
        do {
            _ = try ProfileBackup.validateZipArchive(
                syntheticZip(name: "Claude-work/../escape.txt", unixMode: 0x81a4), expectedRoot: "Claude-work"
            )
            preconditionFailure("ZIP path traversal was accepted.")
        } catch { }
        do {
            _ = try ProfileBackup.validateZipArchive(
                syntheticZip(name: "Claude-work/link", unixMode: 0xa1ff), expectedRoot: "Claude-work"
            )
            preconditionFailure("ZIP symbolic link entry was accepted.")
        } catch { }
        do {
            _ = try ProfileBackup.validateZipArchive(
                syntheticZip(name: "Claude-work/huge.bin", expandedSize: 2_147_483_649, compressedSize: 1, method: 8, unixMode: 0x81a4),
                expectedRoot: "Claude-work"
            )
            preconditionFailure("ZIP expansion bomb was accepted.")
        } catch { }
        do {
            _ = try ProfileBackup.validateZipArchive(Data(validZip.dropLast(5)), expectedRoot: "Claude-work")
            preconditionFailure("Truncated ZIP archive was accepted.")
        } catch { }

        // Real macOS ditto + AES-GCM backup/restore integration round trip with an isolated test key.
        // Uses a unique synthetic profile directory; never touches an actual Claude account.
        let integrationName = "cma-test-" + String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8)).lowercased()
        let integrationProfile = Paths.appSupport + "/Claude-" + integrationName
        let integrationAccount = Account(
            name: integrationName,
            dataDir: integrationProfile,
            appPath: temp + "/SyntheticClaude.app"
        )
        let integrationBackup = URL(fileURLWithPath: temp).appendingPathComponent("profile-integration.cma")
        try fs.createDirectory(atPath: integrationProfile, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        try fs.createDirectory(atPath: integrationProfile + "/Local State", withIntermediateDirectories: true)
        try "original-profile-state".write(
            toFile: integrationProfile + "/Local State/state.txt",
            atomically: true,
            encoding: .utf8
        )
        defer {
            try? fs.removeItem(atPath: integrationProfile)
            let rollbackPrefix = "Claude-" + integrationName + ".pre-restore-"
            if let entries = try? fs.contentsOfDirectory(atPath: Paths.appSupport) {
                for entry in entries where entry.hasPrefix(rollbackPrefix) {
                    try? fs.removeItem(atPath: Paths.appSupport + "/" + entry)
                }
            }
        }
        try ProfileBackup.createBackup(
            profileDirectory: integrationProfile,
            account: integrationAccount,
            destination: integrationBackup,
            keyData: testKey
        )
        let backupAttributes = try fs.attributesOfItem(atPath: integrationBackup.path)
        let backupMode = (backupAttributes[.posixPermissions] as? NSNumber)?.intValue ?? 0o777
        precondition((backupMode & 0o077) == 0,
                     "The encrypted backup file is accessible to other local users.")
        try "mutated-live-profile".write(
            toFile: integrationProfile + "/Local State/state.txt",
            atomically: true,
            encoding: .utf8
        )
        try ProfileBackup.restoreBackup(
            from: integrationBackup,
            profileDirectory: integrationProfile,
            account: integrationAccount,
            keyData: testKey
        )
        let restoredState = try String(
            contentsOfFile: integrationProfile + "/Local State/state.txt",
            encoding: .utf8
        )
        precondition(restoredState == "original-profile-state",
                     "ditto backup/restore integration did not restore the original profile data.")
        precondition(!OperationJournal.pending().contains(where: { $0.accountName == integrationName }),
                     "A successful backup restore left a pending transaction journal.")

        let sample = Data("synthetic profile payload".utf8)
        let sealed = try ProfileBackup.encrypt(sample, keyData: testKey, accountName: "work")
        precondition(sealed != sample && !sealed.isEmpty)
        let opened = try ProfileBackup.decrypt(sealed, keyData: testKey, accountName: "work")
        precondition(opened == sample)
        do {
            _ = try ProfileBackup.decrypt(sealed, keyData: testKey, accountName: "personal")
            preconditionFailure("Backup was decrypted for the wrong account.")
        } catch { }
        var corrupt = sealed
        corrupt[corrupt.count - 1] ^= 0x01
        do {
            _ = try ProfileBackup.decrypt(corrupt, keyData: testKey, accountName: "work")
            preconditionFailure("Tampered backup unexpectedly decrypted.")
        } catch { }

        log("link received")
        log("link received: claude://login/callback?code=private-query#private-fragment")
        log("deliver to work: CLAUDE:private-path")
        log("deliver to work")
        let journal = try String(contentsOfFile: Paths.log, encoding: .utf8)
        precondition(journal.contains("link received") && journal.contains("deliver to work"))
        precondition(!journal.contains("private-") && !journal.lowercased().contains("claude:"))
        
        // A pre-existing symlink at the log path must never redirect log writes.
        try fs.removeItem(atPath: Paths.log)
        let logTarget = temp + "/external-log-target"
        try "do-not-touch".write(toFile: logTarget, atomically: true, encoding: .utf8)
        try fs.createSymbolicLink(atPath: Paths.log, withDestinationPath: logTarget)
        log("this must not reach the symlink target")
        let logTargetContents = try String(contentsOfFile: logTarget, encoding: .utf8)
        precondition(logTargetContents == "do-not-touch")
        try fs.removeItem(atPath: Paths.log)



        // Only one manager process may own the registry/profile mutation lock.
        let lockPath = temp + "/instance-lock/manager.lock"
        guard let firstLock = ManagerInstanceLock.acquire(at: lockPath) else {
            preconditionFailure("The first manager instance could not acquire its lock.")
        }
        precondition(ManagerInstanceLock.acquire(at: lockPath) == nil,
                     "A second manager instance acquired an already-held lock.")
        ManagerInstanceLock.releaseForTesting(firstLock)
        guard let reacquiredLock = ManagerInstanceLock.acquire(at: lockPath) else {
            preconditionFailure("The manager lock was not released after its owner exited.")
        }
        ManagerInstanceLock.releaseForTesting(reacquiredLock)

        let symlinkLockPath = temp + "/instance-lock/symlink.lock"
        let lockTarget = temp + "/instance-lock/foreign-target"
        try "untouched".write(toFile: lockTarget, atomically: true, encoding: .utf8)
        try fs.createSymbolicLink(atPath: symlinkLockPath, withDestinationPath: lockTarget)
        precondition(ManagerInstanceLock.acquire(at: symlinkLockPath) == nil,
                     "The manager lock followed a symbolic link.")
        let lockTargetContents = try String(contentsOfFile: lockTarget, encoding: .utf8)
        precondition(lockTargetContents == "untouched")

        let realLockParent = temp + "/real-lock-parent"
        let linkedLockParent = temp + "/linked-lock-parent"
        try fs.createDirectory(atPath: realLockParent, withIntermediateDirectories: true)
        try fs.createSymbolicLink(atPath: linkedLockParent, withDestinationPath: realLockParent)
        precondition(ManagerInstanceLock.acquire(at: linkedLockParent + "/manager.lock") == nil,
                     "The manager lock accepted a symbolic-link parent directory.")

        // Durable profile-restore journal: create, advance, enumerate, and finish.
        let journalRoot = temp + "/journal-root"
        let journalTarget = Paths.appSupport + "/Claude-JournalRegression"
        let journalID = UUID().uuidString
        let journalRollback = journalTarget + ".pre-restore-" + journalID
        let operationRecord = try OperationJournal.begin(
            accountName: "JournalRegression",
            targetPath: journalTarget,
            rollbackPath: journalRollback,
            id: journalID,
            root: journalRoot
        )
        precondition(operationRecord.phase == JournalPhase.prepared)
        var advancedJournal = operationRecord
        advancedJournal.phase = JournalPhase.originalMoved
        try OperationJournal.update(advancedJournal, root: journalRoot)
        let pendingJournal = OperationJournal.pending(root: journalRoot)
        precondition(pendingJournal == [advancedJournal],
                     "The durable journal did not preserve its latest transaction phase.")
        let journalPath = journalRoot + "/operations/" + operationRecord.id + ".json"
        let journalAttributes = try fs.attributesOfItem(atPath: journalPath)
        let journalPermissions = (journalAttributes[FileAttributeKey.posixPermissions] as? NSNumber)?.intValue ?? 0o777
        precondition((journalPermissions & 0o077) == 0,
                     "The operation journal is accessible to other local users.")
        try OperationJournal.finish(advancedJournal, root: journalRoot)
        precondition(OperationJournal.pending(root: journalRoot).isEmpty,
                     "A completed operation journal was not removed.")

        Registry.save([profile])
        let registryAttributes = try fs.attributesOfItem(atPath: Paths.registry)
        let permissions = (registryAttributes[.posixPermissions] as? NSNumber)?.intValue ?? 0o777
        precondition((permissions & 0o077) == 0)
        print("Passed account cleanup, symlink safety, callback redaction, log privacy and registry permissions.")
    }
}
