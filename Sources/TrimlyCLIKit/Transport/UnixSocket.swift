//
//  UnixSocket.swift
//  TrimlyCLIKit
//
//  The AF_UNIX socket: connect for the tool, bind for the app, and the options
//  every descriptor gets.
//
//  Every descriptor made here is close-on-exec and never raises SIGPIPE. The
//  listener is nonblocking (a dispatch source drains it); a client socket is
//  connected blocking, since an AF_UNIX connect never waits on a network, and
//  `FramedConnection` then switches it to nonblocking.
//

import Darwin

enum UnixSocket {
    /// A connected client descriptor (blocking, close-on-exec, no SIGPIPE).
    /// `.endpointMissing` when nothing serves the path.
    static func connect(path: String) throws -> Int32 {
        try checkFits(path)
        let descriptor = try makeSocket()
        do {
            try withAddress(path) { address, length in
                while true {
                    if Darwin.connect(descriptor, address, length) == 0 { return }
                    let code = errno
                    switch code {
                    case EINTR: continue
                    case EISCONN: return
                    case ENOENT, ECONNREFUSED: throw TransportError.endpointMissing
                    default: throw TransportError.system("connect", code)
                    }
                }
            }
            return descriptor
        } catch {
            Darwin.close(descriptor)
            throw error
        }
    }

    /// The listening descriptor (nonblocking). It removes whatever is at
    /// `path` first, so call it only while holding the owner lock: a PID on
    /// disk cannot prove the owner died, and unlinking a live endpoint strands
    /// every client of it.
    static func bindListener(path: String) throws -> Int32 {
        // Before the unlink: a truncated path would remove some other file.
        try checkFits(path)
        let descriptor = try makeSocket()
        do {
            if unlink(path) != 0, errno != ENOENT {
                throw TransportError.system("unlink", errno)
            }
            try withAddress(path) { address, length in
                guard bind(descriptor, address, length) == 0 else {
                    throw TransportError.system("bind", errno)
                }
            }
            guard chmod(path, 0o600) == 0 else { throw TransportError.system("chmod", errno) }
            guard listen(descriptor, Limits.listenBacklog) == 0 else { throw TransportError.system("listen", errno) }
            try setNonBlocking(descriptor)
            return descriptor
        } catch {
            Darwin.close(descriptor)
            throw error
        }
    }

    // MARK: Descriptor options

    /// Close-on-exec and no SIGPIPE: for sockets made here and accepted ones.
    static func configure(_ descriptor: Int32) throws {
        var yes: Int32 = 1
        guard setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
            throw TransportError.system("setsockopt(SO_NOSIGPIPE)", errno)
        }
        let flags = fcntl(descriptor, F_GETFD)
        guard flags >= 0, fcntl(descriptor, F_SETFD, flags | FD_CLOEXEC) == 0 else {
            throw TransportError.system("fcntl(FD_CLOEXEC)", errno)
        }
    }

    static func setNonBlocking(_ descriptor: Int32) throws {
        let flags = fcntl(descriptor, F_GETFL)
        guard flags >= 0 else { throw TransportError.system("fcntl(F_GETFL)", errno) }
        if flags & O_NONBLOCK != 0 { return }
        guard fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) == 0 else {
            throw TransportError.system("fcntl(O_NONBLOCK)", errno)
        }
    }

    private static func makeSocket() throws -> Int32 {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw TransportError.system("socket", errno) }
        do {
            try configure(descriptor)
        } catch {
            Darwin.close(descriptor)
            throw error
        }
        return descriptor
    }

    /// Refuses a path `sockaddr_un` cannot hold whole. It is never truncated:
    /// a shortened path names a different file.
    private static func checkFits(_ path: String) throws {
        guard !path.utf8.contains(0) else { throw TransportError.system("sockaddr_un", EINVAL) }
        guard path.utf8.count <= Limits.maximumSocketPathBytes else {
            throw TransportError.system("sockaddr_un", ENAMETOOLONG)
        }
    }

    /// `path`, already checked to fit with its NUL, as a `sockaddr_un`.
    private static func withAddress<T>(
        _ path: String,
        _ body: (UnsafePointer<sockaddr>, socklen_t) throws -> T
    ) throws -> T {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { target in
            // The rest of `sun_path` is already zero.
            target.copyBytes(from: path.utf8)
        }
        return try withUnsafePointer(to: &address) { pointer in
            try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                try body(address, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
    }
}
