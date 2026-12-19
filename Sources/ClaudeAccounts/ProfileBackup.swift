import CryptoKit
import Darwin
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

    private static let scratchOwnerName = ".cma-owner"

    private static func makeScratchDirectory(prefix: String, parent: URL) throws -> URL {
        let fm = FileManager.default
        let parentPath = parent.standardizedFileURL.path
        guard (try? fm.destinationOfSymbolicLink(atPath: parentPath)) == nil,
              let parentAttributes = try? fm.attributesOfItem(atPath: parentPath),
              (parentAttributes[.type] as? FileAttributeType) == .typeDirectory else {
            throw ProfileBackupError.invalidTarget
        }
        let directory = parent.appendingPathComponent(prefix + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false,
                               attributes: [.posixPermissions: 0o700])
        let owner = directory.appendingPathComponent(scratchOwnerName)
        let ownerData = Data(String(getpid()).utf8)
        guard fm.createFile(atPath: owner.path, contents: ownerData,
                            attributes: [.posixPermissions: 0o600]) else {
            try? fm.removeItem(at: directory)
            throw ProfileBackupError.operationFailed("Could not mark the private scratch directory owner.")
        }
        return directory
    }

    private static func processIsAlive(_ pid: Int32, currentPID: Int32) -> Bool {
        if pid == currentPID { return true }
        if kill(pid, 0) == 0 { return true }
        return errno != ESRCH
    }

    /// Remove only UUID-named scratch folders created by this app whose owner process has exited.
    /// File deletion is best-effort cleanup, not a guaranteed physical wipe on SSD/APFS.
    static func cleanupOrphanedScratchDirectories(
        temporaryDirectory: URL = FileManager.default.temporaryDirectory,
        profileParent: String = Paths.appSupport,
        currentPID: Int32 = getpid()
    ) -> [String] {
        let fm = FileManager.default
        let roots: [(URL, String)] = [
            (temporaryDirectory.standardizedFileURL, "claude-multi-account-backup-"),
            (URL(fileURLWithPath: profileParent, isDirectory: true).standardizedFileURL, ".claude-restore-")
        ]
        var removed: [String] = []
        for (root, prefix) in roots {
            guard (try? fm.destinationOfSymbolicLink(atPath: root.path)) == nil,
                  let rootAttributes = try? fm.attributesOfItem(atPath: root.path),
                  (rootAttributes[.type] as? FileAttributeType) == .typeDirectory,
                  let children = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else {
                continue
            }
            for child in children {
                let name = child.lastPathComponent
                guard name.hasPrefix(prefix),
                      UUID(uuidString: String(name.dropFirst(prefix.count))) != nil,
                      child.deletingLastPathComponent().standardizedFileURL.path == root.path,
                      (try? fm.destinationOfSymbolicLink(atPath: child.path)) == nil,
                      let attributes = try? fm.attributesOfItem(atPath: child.path),
                      (attributes[.type] as? FileAttributeType) == .typeDirectory else {
                    continue
                }
                let ownerPath = child.appendingPathComponent(scratchOwnerName).path
                // Never remove a just-created directory whose owner marker is absent:
                // another app instance may be between mkdir and marker creation.
                guard fm.fileExists(atPath: ownerPath),
                      (try? fm.destinationOfSymbolicLink(atPath: ownerPath)) == nil,
                      let ownerAttributes = try? fm.attributesOfItem(atPath: ownerPath),
                      (ownerAttributes[.type] as? FileAttributeType) == .typeRegular,
                      ((ownerAttributes[.size] as? NSNumber)?.intValue ?? Int.max) <= 16,
                      let ownerText = try? String(contentsOfFile: ownerPath, encoding: .utf8),
                      let ownerPID = Int32(ownerText.trimmingCharacters(in: .whitespacesAndNewlines)),
                      ownerPID > 0 else { continue }
                if processIsAlive(ownerPID, currentPID: currentPID) { continue }
                do {
                    try fm.removeItem(at: child)
                    removed.append(name)
                } catch {
                    // Keep the path for manual inspection rather than broadening cleanup.
                }
            }
        }
        return removed
    }

    private static func isRealDirectory(_ path: String) -> Bool {
        guard (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) == nil,
              let attributes = try? FileManager.default.attributesOfItem(atPath: path) else { return false }
        return (attributes[.type] as? FileAttributeType) == .typeDirectory
    }

    /// Recover a profile moved aside by restore if the process stopped between the two renames.
    /// Existing rollback folders are preserved whenever the target profile already exists.
    static func recoverInterruptedRestores(
        accounts: [Account],
        profileParent: String = Paths.appSupport,
        processes suppliedProcesses: [ClaudeProcess]? = nil
    ) -> [String] {
        let fm = FileManager.default
        let parent = URL(fileURLWithPath: profileParent, isDirectory: true).standardizedFileURL
        guard (try? fm.destinationOfSymbolicLink(atPath: parent.path)) == nil,
              let parentAttributes = try? fm.attributesOfItem(atPath: parent.path),
              (parentAttributes[.type] as? FileAttributeType) == .typeDirectory else {
            return ["Profile restore recovery skipped: the profile parent directory is not safe."]
        }
        let processes: [ClaudeProcess]
        if let suppliedProcesses {
            processes = suppliedProcesses
        } else {
            do { processes = try ProcessInspector.claudeProcesses() }
            catch { return ["Profile restore recovery skipped because Claude process state is unavailable."] }
        }
        var messages: [String] = []
        for account in accounts where Registry.validName(account.name) {
            let expectedName = account.dataDir == nil ? "Claude" : "Claude-" + account.name
            let target = URL(fileURLWithPath: account.dataDir ?? parent.appendingPathComponent(expectedName).path, isDirectory: true)
                .standardizedFileURL
            guard target.deletingLastPathComponent().path == parent.path, target.lastPathComponent == expectedName,
                  (try? fm.destinationOfSymbolicLink(atPath: target.path)) == nil else {
                messages.append("Restore recovery skipped for \(account.name): profile path validation failed.")
                continue
            }
            let journal = OperationJournal.pending().first {
                $0.accountName == account.name && $0.targetPath == target.path
            }
            if fm.fileExists(atPath: target.path) {
                if let journal { try? OperationJournal.finish(journal) }
                continue
            }
            guard let children = try? fm.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil) else {
                messages.append("Restore recovery skipped for \(account.name): profile directory could not be listed.")
                continue
            }
            let prefix = expectedName + ".pre-restore-"
            let discovered = children.filter {
                let name = $0.lastPathComponent
                return name.hasPrefix(prefix) &&
                       UUID(uuidString: String(name.dropFirst(prefix.count))) != nil &&
                       $0.deletingLastPathComponent().standardizedFileURL.path == parent.path &&
                       (try? fm.destinationOfSymbolicLink(atPath: $0.path)) == nil &&
                       isRealDirectory($0.path)
            }
            let candidates = journal.map { record in
                discovered.filter { $0.path == record.rollbackPath }
            } ?? discovered
            guard candidates.count == 1, let rollback = candidates.first else {
                if candidates.count > 1 {
                    messages.append("Restore recovery skipped for \(account.name): multiple rollback folders need manual selection.")
                }
                continue
            }
            let dataDirectory = target.path
            let executable = account.appPath + "/Contents/MacOS/Claude"
            let processConflict = processes.contains {
                ProcessInspector.hasMisconfiguredProfileArgument(
                    $0, executablePath: executable, dataDirectory: dataDirectory
                ) || ProcessInspector.mayBeUsingProfile($0, dataDirectory: dataDirectory)
            }
            guard !processConflict else {
                messages.append("Restore recovery skipped for \(account.name): a Claude process may be using this profile.")
                continue
            }
            do {
                try fm.moveItem(at: rollback, to: target)
                if let journal { try? OperationJournal.finish(journal) }
                messages.append("Recovered the previous \(account.name) profile after an interrupted restore.")
            } catch {
                messages.append("Could not recover the previous \(account.name) profile automatically; its rollback folder was preserved.")
            }
        }
        return messages
    }

    private static func zipUInt16(_ data: Data, _ offset: Int) -> UInt16? {
        guard offset >= 0, offset <= data.count - 2 else { return nil }
        return UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func zipUInt32(_ data: Data, _ offset: Int) -> UInt32? {
        guard offset >= 0, offset <= data.count - 4 else { return nil }
        return UInt32(data[offset]) | (UInt32(data[offset + 1]) << 8) |
               (UInt32(data[offset + 2]) << 16) | (UInt32(data[offset + 3]) << 24)
    }

    /// Validate the ZIP central directory and every local header before extraction.
    /// The archive is already authenticated by AES-GCM, but size and path checks still
    /// prevent an oversized or malformed archive from expanding onto disk.
    static func validateZipArchive(_ archive: Data, expectedRoot: String) throws -> Int64 {
        let profileName = expectedRoot == "Claude" ? "Claude" : String(expectedRoot.dropFirst("Claude-".count))
        guard (expectedRoot == "Claude" || expectedRoot.hasPrefix("Claude-")),
              Registry.validName(profileName),
              archive.count >= 22, archive.count <= maxArchiveBytes else {
            throw ProfileBackupError.invalidBackup
        }

        // EOCD may be followed by at most the maximum 16-bit ZIP comment.
        let lowerBound = max(0, archive.count - 22 - 65_535)
        var endOffset: Int?
        for offset in stride(from: archive.count - 22, through: lowerBound, by: -1) {
            if zipUInt32(archive, offset) == 0x06054b50 {
                endOffset = offset
                break
            }
        }
        guard let eocd = endOffset,
              let diskNumber = zipUInt16(archive, eocd + 4),
              let centralDisk = zipUInt16(archive, eocd + 6),
              let entriesOnDisk = zipUInt16(archive, eocd + 8),
              let entryCount = zipUInt16(archive, eocd + 10),
              let centralSize = zipUInt32(archive, eocd + 12),
              let centralOffset = zipUInt32(archive, eocd + 16),
              let commentLength = zipUInt16(archive, eocd + 20),
              diskNumber == 0, centralDisk == 0, entriesOnDisk == entryCount,
              entryCount > 0, entryCount < 0xffff,
              centralSize != 0xffff_ffff, centralOffset != 0xffff_ffff,
              eocd + 22 + Int(commentLength) == archive.count,
              UInt64(centralOffset) + UInt64(centralSize) == UInt64(eocd) else {
            throw ProfileBackupError.invalidArchiveLayout
        }

        let centralStart = Int(centralOffset)
        let centralEnd = eocd
        var cursor = centralStart
        var expandedTotal: Int64 = 0
        var seenNames = Set<String>()
        var seenLocalOffsets = Set<UInt32>()
        var localRanges: [Range<Int>] = []

        for _ in 0..<Int(entryCount) {
            guard cursor <= centralEnd - 46,
                  zipUInt32(archive, cursor) == 0x02014b50,
                  let madeBy = zipUInt16(archive, cursor + 4),
                  let flags = zipUInt16(archive, cursor + 8),
                  let method = zipUInt16(archive, cursor + 10),
                  let crc = zipUInt32(archive, cursor + 16),
                  let compressedSize = zipUInt32(archive, cursor + 20),
                  let expandedSize = zipUInt32(archive, cursor + 24),
                  let nameLength = zipUInt16(archive, cursor + 28),
                  let extraLength = zipUInt16(archive, cursor + 30),
                  let entryCommentLength = zipUInt16(archive, cursor + 32),
                  let diskStart = zipUInt16(archive, cursor + 34),
                  let externalAttributes = zipUInt32(archive, cursor + 38),
                  let localOffset = zipUInt32(archive, cursor + 42),
                  compressedSize != 0xffff_ffff, expandedSize != 0xffff_ffff,
                  localOffset != 0xffff_ffff, diskStart == 0,
                  (flags & 0x0001) == 0, (flags & 0x0040) == 0,
                  method == 0 || method == 8 else {
                throw ProfileBackupError.invalidArchiveLayout
            }

            let recordLength = 46 + Int(nameLength) + Int(extraLength) + Int(entryCommentLength)
            guard recordLength <= centralEnd - cursor else {
                throw ProfileBackupError.invalidArchiveLayout
            }
            let nameStart = cursor + 46
            let rawName = archive.subdata(in: nameStart..<(nameStart + Int(nameLength)))
            guard let name = String(data: rawName, encoding: .utf8),
                  !name.isEmpty, !name.unicodeScalars.contains(where: { $0.value == 0 }), !name.contains("\\"),
                  !name.hasPrefix("/"), !name.contains(":"),
                  !name.contains("//") else {
                throw ProfileBackupError.invalidArchiveLayout
            }
            let isDirectory = name.hasSuffix("/")
            let components = name.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            guard let first = components.first, first == expectedRoot,
                  !components.contains(where: { $0 == "." || $0 == ".." || $0.isEmpty }),
                  seenNames.insert(name).inserted else {
                throw ProfileBackupError.invalidArchiveLayout
            }

            // Unix-hosted ZIPs encode the file type in the upper mode bits.
            let hostOS = madeBy >> 8
            if hostOS == 3 || hostOS == 19 {
                let mode = UInt16((externalAttributes >> 16) & 0xffff)
                let fileType = mode & 0xf000
                if fileType == 0xa000 { throw ProfileBackupError.symbolicLinkInArchive }
                guard fileType == 0 || fileType == 0x8000 || fileType == 0x4000 else {
                    throw ProfileBackupError.invalidArchiveLayout
                }
                if fileType == 0x4000 && !isDirectory { throw ProfileBackupError.invalidArchiveLayout }
                if fileType == 0x8000 && isDirectory { throw ProfileBackupError.invalidArchiveLayout }
            }
            if isDirectory && (compressedSize != 0 || expandedSize != 0) {
                throw ProfileBackupError.invalidArchiveLayout
            }

            let (nextTotal, overflow) = expandedTotal.addingReportingOverflow(Int64(expandedSize))
            guard !overflow, nextTotal <= maxExpandedProfileBytes else {
                throw ProfileBackupError.archiveTooLarge
            }
            expandedTotal = nextTotal

            // Verify the corresponding local header and make sure its payload ends
            // before the central directory. This catches forged offsets and lengths.
            guard seenLocalOffsets.insert(localOffset).inserted,
                  UInt64(localOffset) < UInt64(centralOffset) else {
                throw ProfileBackupError.invalidArchiveLayout
            }
            let local = Int(localOffset)
            guard local <= centralStart - 30,
                  zipUInt32(archive, local) == 0x04034b50,
                  let localFlags = zipUInt16(archive, local + 6),
                  let localMethod = zipUInt16(archive, local + 8),
                  let localCRC = zipUInt32(archive, local + 14),
                  let localCompressed = zipUInt32(archive, local + 18),
                  let localExpanded = zipUInt32(archive, local + 22),
                  let localNameLength = zipUInt16(archive, local + 26),
                  let localExtraLength = zipUInt16(archive, local + 28),
                  localFlags == flags, localMethod == method, localNameLength == nameLength else {
                throw ProfileBackupError.invalidArchiveLayout
            }
            let localHeaderLength = 30 + Int(localNameLength) + Int(localExtraLength)
            guard localHeaderLength <= centralStart - local,
                  archive.subdata(in: (local + 30)..<(local + 30 + Int(localNameLength))) == rawName else {
                throw ProfileBackupError.invalidArchiveLayout
            }
            let payloadStart = local + localHeaderLength
            let payloadEnd64 = UInt64(payloadStart) + UInt64(compressedSize)
            guard payloadEnd64 <= UInt64(centralStart) else {
                throw ProfileBackupError.invalidArchiveLayout
            }
            let localRange = local..<Int(payloadEnd64)
            guard !localRanges.contains(where: { localRange.lowerBound < $0.upperBound && $0.lowerBound < localRange.upperBound }) else {
                throw ProfileBackupError.invalidArchiveLayout
            }
            localRanges.append(localRange)
            if (flags & 0x0008) == 0 {
                guard localCRC == crc, localCompressed == compressedSize, localExpanded == expandedSize else {
                    throw ProfileBackupError.invalidArchiveLayout
                }
            }
            if method == 0 && compressedSize != expandedSize {
                throw ProfileBackupError.invalidArchiveLayout
            }
            cursor += recordLength
        }

        // ditto may omit an explicit directory entry for the kept parent; all members
        // are still required to be rooted under expectedRoot above.
        guard cursor == centralEnd else {
            throw ProfileBackupError.invalidArchiveLayout
        }
        return expandedTotal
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

    static func createBackup(profileDirectory: String, account: Account, destination: URL, keyData: Data? = nil) throws {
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

        let scratch = try makeScratchDirectory(
            prefix: "claude-multi-account-backup-",
            parent: FileManager.default.temporaryDirectory
        )
        defer { try? FileManager.default.removeItem(at: scratch) }

        let archive = scratch.appendingPathComponent("profile.zip")
        try runDitto(["-c", "-k", "--rsrc", "--keepParent", profileDirectory, archive.path])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: archive.path)
        try ensureProfileStopped(account)
        guard (try? FileManager.default.destinationOfSymbolicLink(atPath: destination.path)) == nil else {
            throw ProfileBackupError.invalidTarget
        }
        let archiveData = try Data(contentsOf: archive, options: [.mappedIfSafe])
        guard archiveData.count <= maxArchiveBytes else { throw ProfileBackupError.archiveTooLarge }
        let encryptionKey: Data
        if let keyData { encryptionKey = keyData } else { encryptionKey = try loadOrCreateKey() }
        let encrypted = try encrypt(archiveData, keyData: encryptionKey, accountName: account.name)
        try encrypted.write(to: destination, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
    }

    /// The current folder is moved to a rollback path and is never deleted during restore.
    static func restoreBackup(from source: URL, profileDirectory: String, account: Account, keyData: Data? = nil) throws {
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
        let decryptionKey: Data
        if let keyData { decryptionKey = keyData } else { decryptionKey = try loadExistingKey() }
        let plaintext = try decrypt(backupData, keyData: decryptionKey, accountName: account.name)
        guard plaintext.count <= maxArchiveBytes else { throw ProfileBackupError.archiveTooLarge }
        let expectedTopLevel = account.dataDir == nil ? "Claude" : "Claude-" + account.name
        _ = try validateZipArchive(plaintext, expectedRoot: expectedTopLevel)

        // Keep extraction on the profile's volume so the final directory swap is a same-volume rename.
        let parent = (profileDirectory as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
        let scratch = try makeScratchDirectory(
            prefix: ".claude-restore-",
            parent: URL(fileURLWithPath: parent, isDirectory: true)
        )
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
        let operationID = UUID().uuidString
        let rollback = profileDirectory + ".pre-restore-" + operationID
        let journal = try OperationJournal.begin(
            accountName: account.name,
            targetPath: profileDirectory,
            rollbackPath: rollback,
            id: operationID
        )
        if currentExists {
            guard (try? fm.destinationOfSymbolicLink(atPath: profileDirectory)) == nil else {
                try? OperationJournal.finish(journal)
                throw ProfileBackupError.invalidTarget
            }
            do {
                try fm.moveItem(atPath: profileDirectory, toPath: rollback)
                var moved = journal
                moved.phase = .originalMoved
                try OperationJournal.update(moved)
            } catch {
                if !fm.fileExists(atPath: rollback) { try? OperationJournal.finish(journal) }
                throw error
            }
        }
        do {
            try fm.moveItem(at: children[0], to: URL(fileURLWithPath: profileDirectory))
            var installed = journal
            installed.phase = .replacementInstalled
            try OperationJournal.update(installed)
            try OperationJournal.finish(installed)
        } catch {
            if currentExists, fm.fileExists(atPath: rollback), !fm.fileExists(atPath: profileDirectory) {
                do {
                    try fm.moveItem(atPath: rollback, toPath: profileDirectory)
                    try? OperationJournal.finish(journal)
                } catch {
                    // Leave the durable journal and rollback folder for startup recovery.
                }
            } else if !currentExists {
                try? OperationJournal.finish(journal)
            }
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
