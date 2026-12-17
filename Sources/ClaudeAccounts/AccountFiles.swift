import Foundation

/// Derive deletion targets from a validated name. The registry alone cannot establish ownership.
enum AccountFiles {
    private static func isLink(_ path: String) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) != nil
    }

    static func ownsCopy(_ a: Account, root: String = Paths.root) -> Bool {
        let apps = root + "/apps"
        let directory = apps + "/" + a.name
        guard a.dataDir != nil, Registry.validName(a.name),
              a.appPath == directory + "/Claude.app" else { return false }
        return ![root, apps, directory, a.appPath].contains(where: isLink)
    }

    static func isManagedLauncher(_ a: Account, launchers: String = Paths.launchers) -> Bool {
        guard Registry.validName(a.name) else { return false }
        let app = launchers + "/Claude " + a.name + ".app"
        let contents = app + "/Contents"
        let infoPath = contents + "/Info.plist"
        let executable = contents + "/MacOS/launch"
        guard ![app, contents, infoPath, executable].contains(where: isLink),
              let info = NSDictionary(contentsOfFile: infoPath) as? [String: Any],
              info["CFBundleIdentifier"] as? String == "app.claude.multimanager.account.\(a.name)",
              info["app.claude.multimanager.managed"] as? Bool == true,
              info["CFBundleExecutable"] as? String == "launch",
              let script = try? String(contentsOfFile: executable, encoding: .utf8),
              script == "#!/bin/sh\nexec /usr/bin/open \"claudeaccounts://launch/\(a.name)\"\n" else { return false }
        return true
    }

    static func canManageLauncher(_ a: Account, launchers: String = Paths.launchers) -> Bool {
        guard Registry.validName(a.name),
              !isLink((launchers as NSString).deletingLastPathComponent),
              !isLink(launchers) else { return false }
        let app = launchers + "/Claude " + a.name + ".app"
        return !FileManager.default.fileExists(atPath: app) || isManagedLauncher(a, launchers: launchers)
    }

    static func remove(_ a: Account, root: String = Paths.root, launchers: String = Paths.launchers) throws {
        if ownsCopy(a, root: root) {
            try removeIfPresent(a.appPath)
            // rmdir only removes an empty directory. Sibling files belong to the user.
            _ = rmdir((a.appPath as NSString).deletingLastPathComponent)
        }
        if canManageLauncher(a, launchers: launchers),
           isManagedLauncher(a, launchers: launchers) {
            try removeIfPresent(launchers + "/Claude " + a.name + ".app")
        }
    }

    static func removeIfPresent(_ path: String) throws {
        do { try FileManager.default.removeItem(atPath: path) }
        catch let error as CocoaError where error.code == .fileNoSuchFile { }
    }
}
