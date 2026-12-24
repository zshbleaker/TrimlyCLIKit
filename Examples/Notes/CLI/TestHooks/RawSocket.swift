//
//  RawSocket.swift
//  notes
//
//  Only in the build of Integration/process-test.py: the library's socket used
//  by hand, past everything the library does, to see that the other end does not
//  let it through.
//

#if NOTES_PROCESS_TEST
import Darwin
import Foundation

enum RawSocket {
    static func connect(to path: String) throws -> Int32 {
        try open(path) { Darwin.connect($0, $1, $2) }
    }

    /// Takes the socket's place, as a server of the path.
    static func listen(at path: String) throws -> Int32 {
        unlink(path)
        let descriptor = try open(path) { Darwin.bind($0, $1, $2) }
        guard Darwin.listen(descriptor, 8) == 0 else { throw TestHookError("listen: \(errno)") }
        return descriptor
    }

    /// Passes `descriptor` to whoever reads the other end of `channel`.
    static func send(_ descriptor: Int32, over channel: Int32) throws {
        // One SCM_RIGHTS message with one descriptor: a cmsghdr of 12 bytes and the
        // descriptor behind it. Swift does not import the CMSG macros.
        var control = [Int32](repeating: 0, count: 4)
        control[0] = 16
        control[1] = SOL_SOCKET
        control[2] = SCM_RIGHTS
        control[3] = descriptor
        var byte: UInt8 = 0
        let sent = withUnsafeMutableBytes(of: &byte) { byte in
            control.withUnsafeMutableBytes { control in
                var vector = iovec(iov_base: byte.baseAddress, iov_len: 1)
                return withUnsafeMutablePointer(to: &vector) { vector in
                    var message = msghdr()
                    message.msg_iov = vector
                    message.msg_iovlen = 1
                    message.msg_control = control.baseAddress
                    message.msg_controllen = 16
                    return sendmsg(channel, &message, 0)
                }
            }
        }
        guard sent == 1 else { throw TestHookError("sendmsg: \(errno)") }
    }

    static func write(_ data: Data, to descriptor: Int32) throws {
        let written = data.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) }
        guard written == data.count else { throw TestHookError("write: \(errno)") }
    }

    /// The right tool shakes hands and is verified. Then another process, here
    /// `/bin/sh`, writes the request on the same connection.
    static func letAChildWriteTheRequest(socketPath: String, title: String) throws {
        let descriptor = try connect(to: socketPath)
        try write(
            frame(#"{"type":"handshake","service":"TrimlyCLIKit","protocol":{"major":1,"minor":0}}"#),
            to: descriptor
        )
        Terminal.print("welcome: \(try readFrame(from: descriptor))")

        let request = #"{"type":"request","id":"\#(UUID().uuidString)","operation":"notes.add","#
            + #""input":{"title":"\#(title)"}}"#
        let escaped = frame(request).map { String(format: "\\%03o", $0) }.joined()
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        posix_spawn_file_actions_adddup2(&actions, descriptor, 3)
        // It stays for a while: the app asks the kernel who wrote while it can tell.
        let words = ["/bin/sh", "-c", "printf '\(escaped)' >&3; sleep 1"]
        var arguments = words.map { (word: String) in strdup(word) } + [nil]
        var child = pid_t()
        let status = posix_spawn(&child, "/bin/sh", &actions, nil, &arguments, nil)
        guard status == 0 else { throw TestHookError("posix_spawn: \(status)") }

        // An error message, or the end of the connection.
        Terminal.print("answer: \((try? readFrame(from: descriptor)) ?? "closed")")
        var exitStatus: Int32 = 0
        waitpid(child, &exitStatus, 0)
    }

    // MARK: Private

    private static func frame(_ json: String) -> Data {
        let payload = Data(json.utf8)
        return withUnsafeBytes(of: UInt32(payload.count).bigEndian) { Data($0) } + payload
    }

    private static func readFrame(from descriptor: Int32) throws -> String {
        func read(_ count: Int) throws -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: count)
            var done = 0
            while done < count {
                let got = bytes.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress! + done, count - done) }
                guard got > 0 else { throw TestHookError("the connection ended") }
                done += got
            }
            return bytes
        }
        let length = try read(4).reduce(0) { ($0 << 8) | Int($1) }
        guard (1...1_048_576).contains(length) else { throw TestHookError("a frame of \(length) bytes") }
        return String(decoding: try read(length), as: UTF8.self)
    }

    private static func open(
        _ path: String, _ use: (Int32, UnsafePointer<sockaddr>, socklen_t) -> Int32
    ) throws -> Int32 {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { throw TestHookError("path too long") }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw TestHookError("socket: \(errno)") }
        let status = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                use(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard status == 0 else { throw TestHookError("\(path): \(errno)") }
        return descriptor
    }
}
#endif
