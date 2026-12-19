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
