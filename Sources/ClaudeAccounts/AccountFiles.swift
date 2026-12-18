import Foundation

/// Derive deletion targets from validated paths and verify the bundle before removing it.
enum AccountFiles {
    private static func isLink(_ path: String) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) != nil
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
        guard let info = NSDictionary(contentsOfFile: app + "/Contents/Info.plist") as? [String: Any],
              info["CFBundleIdentifier"] as? String == Paths.claudeBundleID else { return false }
        return true
    }

    static func isManagedLauncher(_ account: Account, launchers: String = Paths.launchers) -> Bool {
        guard Registry.validName(account.name) else { return false }
        let app = launchers + "/Claude " + account.name + ".app"
        let contents = app + "/Contents"
        let infoPath = contents + "/Info.plist"
        let executable = contents + "/MacOS/launch"
        guard ![app, contents, infoPath, executable].contains(where: isLink),
              let info = NSDictionary(contentsOfFile: infoPath) as? [String: Any],
              info["CFBundleIdentifier"] as? String == "app.claude.multimanager.account.\(account.name)",
              info["app.claude.multimanager.managed"] as? Bool == true,
              info["CFBundleExecutable"] as? String == "launch",
              let script = try? String(contentsOfFile: executable, encoding: .utf8),
              script == "#!/bin/sh\nexec /usr/bin/open \"claudeaccounts://launch/\(account.name)\"\n" else { return false }
        return true
    }

    static func canManageLauncher(_ account: Account, launchers: String = Paths.launchers) -> Bool {
        guard Registry.validName(account.name),
              !isLink((launchers as NSString).deletingLastPathComponent),
              !isLink(launchers) else { return false }
        let app = launchers + "/Claude " + account.name + ".app"
        // Explicitly reject dangling links too; fileExists follows a dangling link and returns false.
        guard !isLink(app) else { return false }
        return !FileManager.default.fileExists(atPath: app) || isManagedLauncher(account, launchers: launchers)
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
