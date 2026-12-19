import Darwin
import Foundation

enum JournalPhase: String, Codable {
    case prepared
    case originalMoved
    case replacementInstalled
}

struct JournalEntry: Codable, Equatable {
    let id: String
    let accountName: String
    let targetPath: String
    let rollbackPath: String
    var phase: JournalPhase
    let createdAt: Date
}

enum OperationJournalError: Error {
    case unsafeDirectory
    case invalidEntry
    case ioFailure
}

/// Durable, private transaction records for profile directory swaps.
enum OperationJournal {
    static func begin(accountName: String, targetPath: String, rollbackPath: String,
                      root: String = Paths.root) throws -> JournalEntry {
        let id = UUID().uuidString
        let target = URL(fileURLWithPath: targetPath).standardizedFileURL.path
        let rollback = URL(fileURLWithPath: rollbackPath).standardizedFileURL.path
        let expected = accountName == "default" ? "Claude" : "Claude-" + accountName
        guard Registry.validName(accountName) || accountName == "default",
              URL(fileURLWithPath: target).deletingLastPathComponent().path == Paths.appSupport,
              URL(fileURLWithPath: target).lastPathComponent == expected,
              URL(fileURLWithPath: rollback).deletingLastPathComponent().path == Paths.appSupport,
              URL(fileURLWithPath: rollback).lastPathComponent == expected + ".pre-restore-" + id else {
            throw OperationJournalError.invalidEntry
        }
        let entry = JournalEntry(id: id, accountName: accountName, targetPath: target,
                                 rollbackPath: rollback, phase: .prepared, createdAt: Date())
        try write(entry, root: root)
        return entry
    }

    static func update(_ entry: JournalEntry, root: String = Paths.root) throws {
        guard isValid(entry) else { throw OperationJournalError.invalidEntry }
        try write(entry, root: root)
    }

    static func finish(_ entry: JournalEntry, root: String = Paths.root) throws {
        guard isValid(entry) else { throw OperationJournalError.invalidEntry }
        let directory = journalDirectory(root)
        guard !isLink(directory) else { throw OperationJournalError.unsafeDirectory }
        let path = directory + "/" + entry.id + ".json"
        guard !isLink(path) else { throw OperationJournalError.unsafeDirectory }
        if FileManager.default.fileExists(atPath: path) {
            try FileManager.default.removeItem(atPath: path)
        }
    }

    static func pending(root: String = Paths.root) -> [JournalEntry] {
        let directory = journalDirectory(root)
        guard !isLink(root), !isLink(directory),
              let attrs = try? FileManager.default.attributesOfItem(atPath: directory),
              (attrs[.type] as? FileAttributeType) == .typeDirectory,
              let names = try? FileManager.default.contentsOfDirectory(atPath: directory) else { return [] }
        return names.filter { $0.hasSuffix(".json") }.compactMap { name in
            let path = directory + "/" + name
            guard !isLink(path),
                  let attrs = try? FileManager.default.attributesOfItem(atPath: path),
                  (attrs[.type] as? FileAttributeType) == .typeRegular,
                  ((attrs[.size] as? NSNumber)?.intValue ?? Int.max) <= 16_384,
                  let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
                  let entry = try? JSONDecoder().decode(JournalEntry.self, from: data),
                  name == entry.id + ".json", isValid(entry) else { return nil }
            return entry
        }
    }

    private static func journalDirectory(_ root: String) -> String { root + "/operations" }

    private static func isLink(_ path: String) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) != nil
    }

    private static func isValid(_ entry: JournalEntry) -> Bool {
        guard UUID(uuidString: entry.id) != nil,
              Registry.validName(entry.accountName) || entry.accountName == "default" else { return false }
        let expected = entry.accountName == "default" ? "Claude" : "Claude-" + entry.accountName
        let target = URL(fileURLWithPath: entry.targetPath).standardizedFileURL
        let rollback = URL(fileURLWithPath: entry.rollbackPath).standardizedFileURL
        return target.deletingLastPathComponent().path == Paths.appSupport &&
            target.lastPathComponent == expected &&
            rollback.deletingLastPathComponent().path == Paths.appSupport &&
            rollback.lastPathComponent == expected + ".pre-restore-" + entry.id
    }

    private static func write(_ entry: JournalEntry, root: String) throws {
        guard isValid(entry), !isLink(root) else { throw OperationJournalError.invalidEntry }
        let directory = journalDirectory(root)
        do {
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory)
        } catch { throw OperationJournalError.ioFailure }
        guard !isLink(directory) else { throw OperationJournalError.unsafeDirectory }
        let data: Data
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            data = try encoder.encode(entry)
        } catch { throw OperationJournalError.ioFailure }
        let destination = directory + "/" + entry.id + ".json"
        guard !isLink(destination) else { throw OperationJournalError.unsafeDirectory }
        let temporary = directory + "/." + entry.id + "." + UUID().uuidString + ".tmp"
        let fd = Darwin.open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode_t(0o600))
        guard fd >= 0 else { throw OperationJournalError.ioFailure }
        var success = true
        data.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { success = false; return }
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.write(fd, base.advanced(by: offset), bytes.count - offset)
                if count <= 0 { success = false; break }
                offset += count
            }
        }
        if success { success = Darwin.fsync(fd) == 0 }
        _ = Darwin.close(fd)
        guard success, Darwin.rename(temporary, destination) == 0 else {
            _ = Darwin.unlink(temporary)
            throw OperationJournalError.ioFailure
        }
        _ = Darwin.chmod(destination, mode_t(0o600))
        let dirFD = Darwin.open(directory, O_RDONLY)
        if dirFD >= 0 { _ = Darwin.fsync(dirFD); _ = Darwin.close(dirFD) }
    }
}
