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
        try mkdir(launchers + "/Claude personal.app")
        try remove(personal)
        precondition(exists(original) && !exists(launchers + "/Claude personal.app"))

        try mkdir(profile.appPath)
        try mkdir(apps + "/work/sibling")
        try mkdir(launchers + "/Claude work.app")
        try remove(profile)
        precondition(!exists(profile.appPath) && !exists(launchers + "/Claude work.app"))
        precondition(exists(apps + "/work/sibling") && exists(data))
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

        log("link received")
        log("link received: claude://login/callback?code=private-query#private-fragment")
        log("deliver to work: CLAUDE:private-path")
        log("deliver to work")
        let journal = try String(contentsOfFile: Paths.log, encoding: .utf8)
        precondition(journal.contains("link received") && journal.contains("deliver to work"))
        precondition(!journal.contains("private-") && !journal.lowercased().contains("claude:"))

        Registry.save([profile])
        let registryAttributes = try fs.attributesOfItem(atPath: Paths.registry)
        let permissions = (registryAttributes[.posixPermissions] as? NSNumber)?.intValue ?? 0o777
        precondition((permissions & 0o077) == 0)
        print("Passed account cleanup, symlink safety, callback redaction, log privacy and registry permissions.")
    }
}
