import Darwin
import Foundation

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
        do {
            try FileManager.default.createDirectory(
                atPath: parent,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch { return nil }

        let fd = Darwin.open(path, O_RDWR | O_CREAT | O_NOFOLLOW, mode_t(0o600))
        guard fd >= 0 else { return nil }
        var info = stat()
        guard Darwin.fstat(fd, &info) == 0,
              (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
              Darwin.fchmod(fd, mode_t(0o600)) == 0 else {
            _ = Darwin.close(fd)
            return nil
        }
        var lock = Darwin.flock()
        lock.l_type = Int16(F_WRLCK)
        lock.l_whence = Int16(SEEK_SET)
        lock.l_start = 0
        lock.l_len = 0
        guard Darwin.fcntl(fd, F_SETLK, &lock) == 0 else {
            _ = Darwin.close(fd)
            return nil
        }
        return fd
    }

    static func releaseForTesting(_ descriptor: Int32) {
        var lock = Darwin.flock()
        lock.l_type = Int16(F_UNLCK)
        lock.l_whence = Int16(SEEK_SET)
        lock.l_start = 0
        lock.l_len = 0
        _ = Darwin.fcntl(descriptor, F_SETLK, &lock)
        _ = Darwin.close(descriptor)
    }
}
