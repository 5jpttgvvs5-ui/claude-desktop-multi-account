import CryptoKit
import Foundation
import Security

enum ProfileBackupError: LocalizedError {
    case invalidTarget
    case profileMissing
    case archiveTooLarge
    case invalidBackup
    case invalidArchiveLayout
    case symbolicLinkInArchive
    case keychain(OSStatus)
    case operationFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidTarget: return "The profile directory is outside the supported Claude data location."
        case .profileMissing: return "The profile data directory does not exist."
        case .archiveTooLarge: return "The backup archive is larger than the supported size limit."
        case .invalidBackup: return "This file is not a valid backup created by Claude Multi Account, or it has been modified."
        case .invalidArchiveLayout: return "The decrypted archive does not contain exactly one profile directory."
        case .symbolicLinkInArchive: return "The backup contains a symbolic link and was not restored."
        case .keychain(let status): return "The macOS Keychain operation failed (\(status))."
        case .operationFailed(let message): return message
        }
    }
}

/// Profile backups use AES-GCM. The 256-bit key is stored in the current user's Keychain,
/// is not embedded in the app, and is never written beside the backup file.
enum ProfileBackup {
    private static let magic = Data("CLDMABK1".utf8)
    private static let keychainService = "app.claude.multimanager.profile-backup.v1"
    private static let keychainAccount = "local-aes-256-key"
    private static let maxArchiveBytes = 10 * 1024 * 1024 * 1024

    static func dataDirectory(for account: Account) -> String {
        account.dataDir ?? (Paths.appSupport + "/Claude")
    }

    static func isSafeProfileDirectory(_ path: String, for account: Account) -> Bool {
        guard Registry.validName(account.name) else { return false }
        let appSupport = URL(fileURLWithPath: Paths.appSupport).standardizedFileURL.path
        let target = URL(fileURLWithPath: path).standardizedFileURL
        guard target.deletingLastPathComponent().path == appSupport else { return false }
        let expectedName = account.dataDir == nil ? "Claude" : "Claude-" + account.name
        guard target.lastPathComponent == expectedName else { return false }
        let fm = FileManager.default
        return (try? fm.destinationOfSymbolicLink(atPath: appSupport)) == nil &&
               (try? fm.destinationOfSymbolicLink(atPath: target.path)) == nil
    }

    static func encrypt(_ plaintext: Data, keyData: Data, accountName: String) throws -> Data {
        guard keyData.count == 32, Registry.validName(accountName) else {
            throw ProfileBackupError.invalidBackup
        }
        let context = Data(accountName.utf8)
        let sealed = try AES.GCM.seal(plaintext, using: SymmetricKey(data: keyData),
                                      authenticating: context)
        guard let combined = sealed.combined else { throw ProfileBackupError.invalidBackup }
        var output = magic
        output.append(combined)
        return output
    }

    static func decrypt(_ backup: Data, keyData: Data, accountName: String) throws -> Data {
        guard keyData.count == 32, Registry.validName(accountName),
              backup.starts(with: magic), backup.count > magic.count else {
            throw ProfileBackupError.invalidBackup
        }
        do {
            let box = try AES.GCM.SealedBox(combined: Data(backup.dropFirst(magic.count)))
            return try AES.GCM.open(box, using: SymmetricKey(data: keyData),
                                    authenticating: Data(accountName.utf8))
        } catch {
            throw ProfileBackupError.invalidBackup
        }
    }

    static func createBackup(profileDirectory: String, account: Account, destination: URL) throws {
        guard isSafeProfileDirectory(profileDirectory, for: account) else {
            throw ProfileBackupError.invalidTarget
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: profileDirectory, isDirectory: &isDirectory),
              isDirectory.boolValue else { throw ProfileBackupError.profileMissing }
        try rejectSymbolicLinks(in: URL(fileURLWithPath: profileDirectory, isDirectory: true))

        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("claude-multi-account-backup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: scratch) }

        let archive = scratch.appendingPathComponent("profile.zip")
        try runDitto(["-c", "-k", "--sequesterRsrc", "--keepParent", profileDirectory, archive.path])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: archive.path)
        let archiveData = try Data(contentsOf: archive)
        guard archiveData.count <= maxArchiveBytes else { throw ProfileBackupError.archiveTooLarge }
        let encrypted = try encrypt(archiveData, keyData: loadOrCreateKey(), accountName: account.name)
        try encrypted.write(to: destination, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
    }

    /// Restores into a stopped profile. The previous directory is moved to a uniquely named rollback
    /// directory and intentionally kept; it is never deleted as part of successful restore.
    static func restoreBackup(from source: URL, profileDirectory: String, account: Account) throws {
        guard isSafeProfileDirectory(profileDirectory, for: account) else {
            throw ProfileBackupError.invalidTarget
        }
        let attributes = try FileManager.default.attributesOfItem(atPath: source.path)
        let sourceSize = (attributes[.size] as? NSNumber)?.intValue ?? 0
        guard sourceSize > 0, sourceSize <= maxArchiveBytes + 128 else {
            throw ProfileBackupError.archiveTooLarge
        }
        let backup = try Data(contentsOf: source)
        let plaintext = try decrypt(backup, keyData: loadOrCreateKey(), accountName: account.name)
        guard plaintext.count <= maxArchiveBytes else { throw ProfileBackupError.archiveTooLarge }

        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("claude-multi-account-restore-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: scratch) }

        let archive = scratch.appendingPathComponent("profile.zip")
        let extraction = scratch.appendingPathComponent("extracted", isDirectory: true)
        try plaintext.write(to: archive, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: archive.path)
        try FileManager.default.createDirectory(at: extraction, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        try runDitto(["-x", "-k", archive.path, extraction.path])

        let children = try FileManager.default.contentsOfDirectory(at: extraction,
                                                                   includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                                                                   options: [.skipsHiddenFiles])
        guard children.count == 1,
              try children[0].resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
            throw ProfileBackupError.invalidArchiveLayout
        }
        try rejectSymbolicLinks(in: children[0])

        let fm = FileManager.default
        let parent = (profileDirectory as NSString).deletingLastPathComponent
        try fm.createDirectory(atPath: parent, withIntermediateDirectories: true)
        let currentExists = fm.fileExists(atPath: profileDirectory)
        let rollback = profileDirectory + ".pre-restore-" + UUID().uuidString
        if currentExists {
            guard (try? fm.destinationOfSymbolicLink(atPath: profileDirectory)) == nil else {
                throw ProfileBackupError.invalidTarget
            }
            try fm.moveItem(atPath: profileDirectory, toPath: rollback)
        }
        do {
            try fm.moveItem(at: children[0], to: URL(fileURLWithPath: profileDirectory))
        } catch {
            if currentExists { try? fm.moveItem(atPath: rollback, toPath: profileDirectory) }
            throw error
        }
    }

    private static func rejectSymbolicLinks(in root: URL) throws {
        guard let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.isSymbolicLinkKey], options: []
        ) else { throw ProfileBackupError.invalidArchiveLayout }
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey])
            if values.isSymbolicLink == true { throw ProfileBackupError.symbolicLinkInArchive }
        }
    }

    private static func runDitto(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() }
        catch { throw ProfileBackupError.operationFailed("Could not start the macOS archive tool.") }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw ProfileBackupError.operationFailed("The macOS archive tool failed.")
        }
    }

    private static func loadOrCreateKey() throws -> Data {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess, let key = result as? Data, key.count == 32 { return key }
        guard status == errSecItemNotFound else { throw ProfileBackupError.keychain(status) }

        var random = [UInt8](repeating: 0, count: 32)
        let randomStatus = random.withUnsafeMutableBytes { bytes in
            SecRandomCopyBytes(kSecRandomDefault, bytes.count, bytes.baseAddress!)
        }
        guard randomStatus == errSecSuccess else { throw ProfileBackupError.keychain(randomStatus) }
        let key = Data(random)
        var add = query
        add.removeValue(forKey: kSecReturnData as String)
        add.removeValue(forKey: kSecMatchLimit as String)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        add[kSecValueData as String] = key
        let addStatus = SecItemAdd(add as CFDictionary, nil)
        if addStatus == errSecDuplicateItem { return try loadOrCreateKey() }
        guard addStatus == errSecSuccess else { throw ProfileBackupError.keychain(addStatus) }
        return key
    }
}
