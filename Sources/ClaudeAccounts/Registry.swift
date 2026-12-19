import Darwin
import Foundation

/// One Claude desktop account: its own data folder and its own copy of Claude.app.
struct Account: Identifiable, Hashable {
    var name: String
    /// nil = Claude's default data folder
    var dataDir: String?
    var appPath: String
    var id: String { name }
}

enum Paths {
    static let home = FileManager.default.homeDirectoryForCurrentUser.path
    static let appSupport = home + "/Library/Application Support"
    // Same location the original shell tool used, so existing setups keep working.
    // CLAUDE_MULTI_ACCOUNT_ROOT lets tests and README screenshots use a throwaway registry.
    static let root = ProcessInfo.processInfo.environment["CLAUDE_MULTI_ACCOUNT_ROOT"] ?? appSupport + "/claude-multi-account"
    static let registry = root + "/accounts.tsv"
    static let apps = root + "/apps"
    static let launchers = home + "/Applications/Claude Multi Account"
    static let log = root + "/claude-multi-account.log"
    static let agentLabel = "app.claude.multimanager.router"
    static let agentPlist = home + "/Library/LaunchAgents/" + agentLabel + ".plist"
    static let launchServicesPrefs = home + "/Library/Preferences/com.apple.LaunchServices/com.apple.launchservices.secure.plist"

    // Where earlier setups left their Claude-<name> data folders (overridable for README screenshots).
    static let importScanDir = ProcessInfo.processInfo.environment["CLAUDE_MULTI_ACCOUNT_IMPORT_DIR"] ?? appSupport

    static let claudeBundleID = "com.anthropic.claudefordesktop"

    /// The installed Claude.app every account copy is cloned from.
    static var sourceApp: String? {
        ["/Applications/Claude.app", home + "/Applications/Claude.app"]
            .first { FileManager.default.fileExists(atPath: $0 + "/Contents/Info.plist") }
    }
}

func log(_ message: String) {
    // Never persist a callback URL: authentication material may appear in any URL component.
    guard message.range(of: "claude:", options: .caseInsensitive) == nil else { return }
    let fm = FileManager.default
    guard (try? fm.destinationOfSymbolicLink(atPath: Paths.root)) == nil else { return }
    try? fm.createDirectory(atPath: Paths.root, withIntermediateDirectories: true,
                            attributes: [.posixPermissions: 0o700])
    try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: Paths.root)
    guard (try? fm.destinationOfSymbolicLink(atPath: Paths.log)) == nil else { return }
    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"
    let line = "\(f.string(from: Date())) \(message)\n"

    // Open the log without following a symlink. A separate lstat-style check above
    // is not sufficient on its own because the path can be swapped before open().
    let descriptor = Darwin.open(Paths.log, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW, mode_t(0o600))
    guard descriptor >= 0 else { return }
    defer { _ = Darwin.close(descriptor) }
    guard Darwin.fchmod(descriptor, mode_t(0o600)) == 0 else { return }

    let bytes = Array(line.utf8)
    var offset = 0
    while offset < bytes.count {
        let written = bytes.withUnsafeBytes { storage -> Int in
            guard let base = storage.baseAddress else { return -1 }
            return Darwin.write(descriptor, base.advanced(by: offset), bytes.count - offset)
        }
        guard written > 0 else { return }
        offset += written
    }
}

/// accounts.tsv: name <TAB> data dir ("-" = Claude default) <TAB> app path
enum Registry {
    static func load() -> [Account] {
        // Treat the registry as untrusted local input. Refuse symlinks, non-regular files,
        // and oversized files rather than following an arbitrary path or parsing unbounded data.
        let fm = FileManager.default
        guard (try? fm.destinationOfSymbolicLink(atPath: Paths.root)) == nil,
              (try? fm.destinationOfSymbolicLink(atPath: Paths.registry)) == nil,
              let attributes = try? fm.attributesOfItem(atPath: Paths.registry),
              (attributes[.type] as? FileAttributeType) == .typeRegular,
              ((attributes[.size] as? NSNumber)?.intValue ?? Int.max) <= 1_048_576,
              let text = try? String(contentsOfFile: Paths.registry, encoding: .utf8) else { return [] }
        var seen = Set<String>()
        return text.split(separator: "\n").compactMap { line in
            guard !line.hasPrefix("#") else { return nil }
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 3, validName(fields[0]) else { return nil }
            guard seen.insert(fields[0].lowercased()).inserted else { return nil }

            if fields[1] == "-" {
                let storedDefault = URL(fileURLWithPath: fields[2]).standardizedFileURL.path
                let allowedDefaults = Set([
                    "/Applications/Claude.app",
                    Paths.home + "/Applications/Claude.app"
                ])
                guard allowedDefaults.contains(storedDefault) else { return nil }
                return Account(name: fields[0], dataDir: nil,
                               appPath: Paths.sourceApp ?? storedDefault)
            }

            let expectedData = Paths.appSupport + "/Claude-" + fields[0]
            let expectedApp = Paths.apps + "/" + fields[0] + "/Claude.app"
            guard URL(fileURLWithPath: fields[1]).standardizedFileURL.path ==
                    URL(fileURLWithPath: expectedData).standardizedFileURL.path,
                  URL(fileURLWithPath: fields[2]).standardizedFileURL.path ==
                    URL(fileURLWithPath: expectedApp).standardizedFileURL.path else { return nil }
            return Account(name: fields[0], dataDir: expectedData, appPath: expectedApp)
        }

    }

    static func save(_ accounts: [Account]) {
        let fm = FileManager.default
        guard (try? fm.destinationOfSymbolicLink(atPath: Paths.root)) == nil,
              (try? fm.destinationOfSymbolicLink(atPath: Paths.registry)) == nil else { return }
        try? fm.createDirectory(atPath: Paths.root, withIntermediateDirectories: true,
                                attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: Paths.root)
        let text = accounts.map { "\($0.name)\t\($0.dataDir ?? "-")\t\($0.appPath)\n" }.joined()
        try? text.write(toFile: Paths.registry, atomically: true, encoding: .utf8)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Paths.registry)
    }

    static func validName(_ s: String) -> Bool {
        s.range(of: "^[A-Za-z0-9][A-Za-z0-9_-]{0,30}\\z", options: .regularExpression) != nil
    }
}
