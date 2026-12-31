import Foundation
import Darwin

/// The kernel owns the lease: a crash releases it without deleting a stale file.
/// Hold this object for the app's lifetime, before constructing any UI/model owner.
public final class NativeInstanceLease: @unchecked Sendable {
    private let descriptor: Int32
    public init(directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        let path = directory.appendingPathComponent("native-instance.lock").path
        let fd = open(path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Failure("Cannot open the native instance lock") }
        var metadata = stat()
        guard fstat(fd, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG,
              metadata.st_uid == geteuid(), metadata.st_mode & 0o077 == 0,
              metadata.st_nlink == 1 else {
            close(fd)
            throw Failure("Refusing an untrusted native instance lock")
        }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            throw Failure("Another Lillo native instance already owns this library")
        }
        descriptor = fd
    }
    deinit {
        // A duplicated descriptor can outlive this owner during process launch.
        // End the lease explicitly instead of waiting for every copy to close.
        _ = flock(descriptor, LOCK_UN)
        close(descriptor)
    }
    private struct Failure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }
}
