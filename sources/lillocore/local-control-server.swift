import Foundation
import Darwin

/// Same-user, private Unix transport. One bounded request per connection;
/// blocking socket I/O stays on a dedicated utility queue, never the UI actor.
public final class LocalControlServer: @unchecked Sendable {
    public let endpoint: URL
    private let directory: URL
    private let listener: Int32
    private let lock = NSLock()
    private var stopped = false
    private let handler: @Sendable (Data) async -> Data
    private let replied: @Sendable (Data) async -> Void
    private let queue = DispatchQueue(label: "ca.theliminals.lillo.native-control", qos: .utility)

    public init(directory: URL, replied: @escaping @Sendable (Data) async -> Void = { _ in }, handler: @escaping @Sendable (Data) async -> Data) throws {
        self.directory = directory
        endpoint = directory.appendingPathComponent("control.sock")
        self.handler = handler
        self.replied = replied
        guard endpoint.path.utf8.count < 104 else { throw CocoaError(.fileWriteInvalidFileName) }
        // mkdir is exclusive: never reuse, chmod or remove another owner's path.
        guard mkdir(directory.path, 0o700) == 0 else { throw POSIXError(.EEXIST) }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { rmdir(directory.path); throw POSIXError(.ENFILE) }
        listener = fd
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        _ = withUnsafeMutableBytes(of: &address.sun_path) { destination in
            endpoint.path.withCString { source in memcpy(destination.baseAddress!, source, strlen(source) + 1) }
        }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, chmod(endpoint.path, 0o600) == 0, listen(fd, 4) == 0 else {
            close(fd); unlink(endpoint.path); rmdir(directory.path)
            throw POSIXError(.EADDRINUSE)
        }
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        queue.async { [self] in run() }
    }

    public func stop() {
        lock.withLock {
            guard !stopped else { return }
            stopped = true
            // The worker alone closes the FD, avoiding FD-reuse races.
            _ = Darwin.shutdown(listener, SHUT_RDWR)
        }
    }

    private var isStopped: Bool { lock.withLock { stopped } }
    private func run() {
        defer { close(listener); unlink(endpoint.path); rmdir(directory.path) }
        while !isStopped {
            var readiness = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
            guard poll(&readiness, 1, 100) > 0 else { continue }
            if isStopped { break }
            let client = accept(listener, nil, nil)
            if client < 0 { if errno == EINTR || errno == EAGAIN { continue }; break }
            // Accepted sockets inherit O_NONBLOCK on some platforms. Per-client
            // receive/send deadlines below require blocking mode.
            _ = fcntl(client, F_SETFL, 0)
            if !isStopped { serve(client) }
            close(client)
        }
    }

    private func serve(_ client: Int32) {
        var uid: uid_t = 0, gid: gid_t = 0
        guard getpeereid(client, &uid, &gid) == 0, uid == geteuid() else { return }
        var timeout = timeval(tv_sec: 1, tv_usec: 0)
        var enabled: Int32 = 1
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size))
        var request = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        // An absolute budget prevents a trickle client keeping the worker forever.
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !isStopped && ContinuousClock.now < deadline {
            let count = recv(client, &buffer, buffer.count, 0)
            if count == 0 { break }
            guard count > 0, request.count + count <= 131_072 else { return }
            request.append(contentsOf: buffer.prefix(count))
        }
        guard !isStopped, ContinuousClock.now < deadline, !request.isEmpty else { return }
        let result = ControlResponseBox()
        let payload = request
        let task = Task { [handler] in
            guard !Task.isCancelled else { return }
            result.complete(await handler(payload))
        }
        guard result.finished.wait(timeout: .now() + 3) == .success else { task.cancel(); return }
        guard !isStopped, let response = result.read(), response.count <= 2_000_000 else { return }
        let sentAll = response.withUnsafeBytes { bytes -> Bool in
            var offset = 0
            let sendDeadline = ContinuousClock.now.advanced(by: .seconds(2))
            while offset < bytes.count {
                guard !isStopped, ContinuousClock.now < sendDeadline else { return false }
                let count = send(client, bytes.baseAddress!.advanced(by: offset), bytes.count - offset, 0)
                guard count > 0 else { return false }
                offset += count
            }
            return true
        }
        if sentAll { Task { [replied] in await replied(payload) } }
    }
}

private final class ControlResponseBox: @unchecked Sendable {
    let finished = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var value: Data?
    func complete(_ value: Data) { lock.withLock { self.value = value }; finished.signal() }
    func read() -> Data? { lock.withLock { value } }
}
