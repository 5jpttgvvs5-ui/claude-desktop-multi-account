import Darwin
import Foundation

@_silgen_name("flock")
private func systemFlock(_ descriptor: Int32, _ operation: Int32) -> Int32

/// Prevents two manager processes from mutating the same account registry and profiles.
enum ManagerInstanceLock {
    private static var heldDescriptor: Int32?

    static func acquireForApplication() -> Bool {
        guard heldDescriptor == nil else { return true }
        guard let descriptor = acquire(at: Paths.root + "/manager.lock") else { return false }
        heldDescriptor = descriptor
        return true
    }

    /// Exposed internally so regression tests can verify cross-process-style lock contention.
    static func acquire(at path: String) -> Int32? {
        let parent = (path as NSString).deletingLastPathComponent
        let name = (path as NSString).lastPathComponent
        guard !name.isEmpty, name != ".", name != ".." else { return nil }
        do {
            try FileManager.default.createDirectory(
                atPath: parent,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch { return nil }
        guard (try? FileManager.default.destinationOfSymbolicLink(atPath: parent)) == nil else {
            return nil
        }
        let directoryFD = Darwin.open(parent, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard directoryFD >= 0 else { return nil }
        defer { _ = Darwin.close(directoryFD) }
        var directoryInfo = stat()
        guard Darwin.fstat(directoryFD, &directoryInfo) == 0,
              (directoryInfo.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR),
              Darwin.fchmod(directoryFD, mode_t(0o700)) == 0 else { return nil }

        // Resolve the lock file relative to the already-open directory descriptor.
        // This prevents a path swap between validating the parent and opening the file.
        let fd = Darwin.openat(directoryFD, name, O_RDWR | O_CREAT | O_NOFOLLOW, mode_t(0o600))
        guard fd >= 0 else { return nil }
        var info = stat()
        guard Darwin.fstat(fd, &info) == 0,
              (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
              info.st_nlink == 1,
              Darwin.fchmod(fd, mode_t(0o600)) == 0 else {
            _ = Darwin.close(fd)
            return nil
        }
        guard systemFlock(fd, LOCK_EX | LOCK_NB) == 0 else {
            _ = Darwin.close(fd)
            return nil
        }
        return fd
    }

    static func releaseForTesting(_ descriptor: Int32) {
        _ = systemFlock(descriptor, LOCK_UN)
        _ = Darwin.close(descriptor)
    }
}
