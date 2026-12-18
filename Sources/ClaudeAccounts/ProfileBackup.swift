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
    case keyUnavailable
    case keyAlreadyPresent
    case keychain(OSStatus)
    case operationFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidTarget: return "The profile directory is outside the supported Claude data location."
        case .profileMissing: return "The profile data directory does not exist."
        case .archiveTooLarge: return "The profile exceeds the safe backup size limit for this version."
        case .invalidBackup: return "This file is not a valid backup created by Claude Multi Account, or it has been modified."
        case .invalidArchiveLayout: return "The decrypted archive does not contain exactly the expected profile directory."
        case .symbolicLinkInArchive: return "The backup contains a symbolic link and was not restored."
        case .keyUnavailable: return "The backup encryption key is missing from this Mac's Keychain. Import the recovery key file before restoring this backup."
        case .keyAlreadyPresent: return "This Mac already has a backup encryption key. It was not replaced, to protect backups already created on this Mac."
        case .keychain(let status): return "The macOS Keychain operation failed (\(status))."
        case .operationFailed(let message): return message
        }
    }
}

/// Local AES-GCM backups. Keys are device-only and intentionally not exported with the archive.
enum ProfileBackup {
    private static let magic = Data("CLDMABK1".utf8)
    private static let recoveryKeyMagic = Data("CLDMKEY1".utf8)
    private static let keychainService = "app.claude.multimanager.profile-backup.v1"
    private static let keychainAccount = "local-aes-256-key"
    // CryptoKit AES.GCM is one-shot here; cap sizes rather than risking an unbounded RAM spike.
    private static let maxArchiveBytes = 512 * 1024 * 1024
    private static let maxExpandedProfileBytes: Int64 = 2 * 1024 * 1024 * 1024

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

    private static func ensureProfileStopped(_ account: Account) throws {
        let directory = dataDirectory(for: account)
        let processes = try ProcessInspector.claudeProcesses()
        let executable = account.appPath + "/Contents/MacOS/Claude"
        guard !processes.contains(where: {
            ProcessInspector.hasMisconfiguredProfileArgument(
                $0, executablePath: executable, dataDirectory: directory
            ) || ProcessInspector.mayBeUsingProfile($0, dataDirectory: directory)
        }) else {
            throw ProfileBackupError.operationFailed("Quit Claude for this profile before backing it up or restoring it.")
        }
    }

    private static func sizeOfRegularFiles(in root: URL) throws -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey], options: []
        ) else { throw ProfileBackupError.invalidArchiveLayout }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey])
            if values.isSymbolicLink == true { throw ProfileBackupError.symbolicLinkInArchive }
            if values.isRegularFile == true {
                let size = Int64(values.fileSize ?? 0)
                let (next, overflow) = total.addingReportingOverflow(size)
                guard !overflow, next <= maxExpandedProfileBytes else { throw ProfileBackupError.archiveTooLarge }
                total = next
            }
        }
        return total
    }

    /// The recovery-key file contains the raw 256-bit key in Base64. Anyone holding it
    /// and a backup can decrypt that profile; it must be stored separately and securely.
    static func makeRecoveryKeyDocument(keyData: Data) throws -> Data {
        guard keyData.count == 32 else { throw ProfileBackupError.invalidBackup }
        return recoveryKeyMagic + Data(keyData.base64EncodedString().utf8)
    }

    static func parseRecoveryKeyDocument(_ document: Data) throws -> Data {
        guard document.starts(with: recoveryKeyMagic),
              let encoded = String(data: document.dropFirst(recoveryKeyMagic.count), encoding: .utf8),
              let key = Data(base64Encoded: encoded.trimmingCharacters(in: .whitespacesAndNewlines)),
              key.count == 32 else { throw ProfileBackupError.invalidBackup }
        return key
    }

    static func exportRecoveryKey(to destination: URL) throws {
        guard (try? FileManager.default.destinationOfSymbolicLink(atPath: destination.path)) == nil else {
            throw ProfileBackupError.invalidTarget
        }
        let document = try makeRecoveryKeyDocument(keyData: loadExistingKey())
        try writePrivateFile(document, to: destination)
    }

    /// Write sensitive bytes to a same-directory temporary file created as 0600, then atomically install it.
    /// This avoids a window where a plaintext recovery key exists with the user's default umask permissions.
    static func writePrivateFile(_ data: Data, to destination: URL) throws {
        let fm = FileManager.default
        guard (try? fm.destinationOfSymbolicLink(atPath: destination.path)) == nil else {
            throw ProfileBackupError.invalidTarget
        }
        let directory = destination.deletingLastPathComponent()
        let temporary = directory.appendingPathComponent(".cma-private-\(UUID().uuidString).tmp")
        guard fm.createFile(atPath: temporary.path, contents: Data(),
                            attributes: [.posixPermissions: 0o600]) else {
            throw ProfileBackupError.operationFailed("Could not create a protected temporary file for the recovery key.")
        }
        do {
            let handle = try FileHandle(forWritingTo: temporary)
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()

            if fm.fileExists(atPath: destination.path) {
                _ = try fm.replaceItemAt(destination, withItemAt: temporary)
            } else {
                try fm.moveItem(at: temporary, to: destination)
            }
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
        } catch {
            try? fm.removeItem(at: temporary)
            throw error
        }
    }

    static func importRecoveryKey(from source: URL) throws {
        guard (try? FileManager.default.destinationOfSymbolicLink(atPath: source.path)) == nil else {
            throw ProfileBackupError.invalidTarget
        }
        let attributes = try FileManager.default.attributesOfItem(atPath: source.path)
        let fileSize = (attributes[.size] as? NSNumber)?.intValue ?? Int.max
        guard (attributes[.type] as? FileAttributeType) == .typeRegular,
              fileSize > 0, fileSize <= 128 else {
            throw ProfileBackupError.invalidBackup
        }
        let key = try parseRecoveryKeyDocument(Data(contentsOf: source, options: [.mappedIfSafe]))
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecValueData as String: key
        ]
        let status = SecItemAdd(query as CFDictionary, nil)
        if status == errSecDuplicateItem { throw ProfileBackupError.keyAlreadyPresent }
        guard status == errSecSuccess else { throw ProfileBackupError.keychain(status) }
    }

    static func encrypt(_ plaintext: Data, keyData: Data, accountName: String) throws -> Data {
        guard keyData.count == 32, Registry.validName(accountName) else {
            throw ProfileBackupError.invalidBackup
        }
        let sealed = try AES.GCM.seal(plaintext, using: SymmetricKey(data: keyData),
                                      authenticating: Data(accountName.utf8))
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
        try ensureProfileStopped(account)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: profileDirectory, isDirectory: &isDirectory),
              isDirectory.boolValue else { throw ProfileBackupError.profileMissing }
        let profileURL = URL(fileURLWithPath: profileDirectory, isDirectory: true)
        try rejectSymbolicLinks(in: profileURL)
        _ = try sizeOfRegularFiles(in: profileURL)

        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("claude-multi-account-backup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: scratch) }

        let archive = scratch.appendingPathComponent("profile.zip")
        try runDitto(["-c", "-k", "--sequesterRsrc", "--keepParent", profileDirectory, archive.path])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: archive.path)
        try ensureProfileStopped(account)
        guard (try? FileManager.default.destinationOfSymbolicLink(atPath: destination.path)) == nil else {
            throw ProfileBackupError.invalidTarget
        }
        let archiveData = try Data(contentsOf: archive, options: [.mappedIfSafe])
        guard archiveData.count <= maxArchiveBytes else { throw ProfileBackupError.archiveTooLarge }
        let encrypted = try encrypt(archiveData, keyData: loadOrCreateKey(), accountName: account.name)
        try encrypted.write(to: destination, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
    }

    /// The current folder is moved to a rollback path and is never deleted during restore.
    static func restoreBackup(from source: URL, profileDirectory: String, account: Account) throws {
        guard isSafeProfileDirectory(profileDirectory, for: account),
              (try? FileManager.default.destinationOfSymbolicLink(atPath: source.path)) == nil else {
            throw ProfileBackupError.invalidTarget
        }
        try ensureProfileStopped(account)
        let attributes = try FileManager.default.attributesOfItem(atPath: source.path)
        guard (attributes[.type] as? FileAttributeType) == .typeRegular else {
            throw ProfileBackupError.invalidBackup
        }
        let sourceSize = (attributes[.size] as? NSNumber)?.intValue ?? 0
        guard sourceSize > 0, sourceSize <= maxArchiveBytes + 128 else {
            throw ProfileBackupError.archiveTooLarge
        }
        let backupData = try Data(contentsOf: source, options: [.mappedIfSafe])
        let plaintext = try decrypt(backupData, keyData: loadExistingKey(), accountName: account.name)
        guard plaintext.count <= maxArchiveBytes else { throw ProfileBackupError.archiveTooLarge }

        // Keep extraction on the profile's volume so the final directory swap is a same-volume rename.
        let parent = (profileDirectory as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
        let scratch = URL(fileURLWithPath: parent, isDirectory: true)
            .appendingPathComponent(".claude-restore-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false,
                                                 attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: scratch) }

        let archive = scratch.appendingPathComponent("profile.zip")
        let extraction = scratch.appendingPathComponent("extracted", isDirectory: true)
        try plaintext.write(to: archive, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: archive.path)
        try FileManager.default.createDirectory(at: extraction, withIntermediateDirectories: false,
                                                 attributes: [.posixPermissions: 0o700])
        try runDitto(["-x", "-k", archive.path, extraction.path])

        let children = try FileManager.default.contentsOfDirectory(at: extraction,
                                                                   includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                                                                   options: [.skipsHiddenFiles])
        let expectedTopLevel = account.dataDir == nil ? "Claude" : "Claude-" + account.name
        guard children.count == 1, children[0].lastPathComponent == expectedTopLevel,
              try children[0].resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
            throw ProfileBackupError.invalidArchiveLayout
        }
        try rejectSymbolicLinks(in: children[0])
        _ = try sizeOfRegularFiles(in: children[0])

        // Recheck after decompression and immediately before moving the live profile.
        try ensureProfileStopped(account)
        let fm = FileManager.default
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

    private static func loadExistingKey() throws -> Data {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let key = result as? Data, key.count == 32 else {
            if status == errSecItemNotFound { throw ProfileBackupError.keyUnavailable }
            throw ProfileBackupError.keychain(status)
        }
        return key
    }
}
