//
//  FirstFrame.swift
//  TrimlyCLIKit
//
//  The hello, read from the bare descriptor and not a byte further.
//
//  A tool sends its request only after it got our answer. Bytes that are there
//  earlier were written by somebody else, who then handed the socket to the
//  tool. `FramedConnection` reads ahead, on a thread of its own, so it cannot say
//  for certain that nothing had arrived. Here what is left stays in the kernel,
//  where one call tells.
//

import Darwin
import Foundation

enum FirstFrame {
    /// The payload of the next frame. Leaves what follows it unread. Holds no thread
    /// while it waits, and fails like `FramedConnection.receive`.
    static func receive(on descriptor: Int32, timeout: Duration) async throws -> Data {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        let header = try await read(Limits.headerLength, from: descriptor, before: deadline)
        let length = header.reduce(0) { ($0 << 8) | Int($1) }
        guard (1...Limits.maximumPayload).contains(length) else {
            throw TransportError.frame(.invalidLength(length))
        }
        return try await read(length, from: descriptor, before: deadline)
    }

    /// Whether the peer has sent anything that was not read yet.
    static func hasMore(on descriptor: Int32) -> Bool {
        var byte: UInt8 = 0
        return recv(descriptor, &byte, 1, MSG_PEEK | MSG_DONTWAIT) > 0
    }

    private static func read(
        _ count: Int, from descriptor: Int32, before deadline: ContinuousClock.Instant
    ) async throws -> Data {
        var data = Data()
        var chunk = [UInt8](repeating: 0, count: min(count, Limits.readChunk))
        // A tool says hello as soon as it is connected, so the first pauses are short.
        var pause: Duration = .milliseconds(1)
        while data.count < count {
            let received = recv(descriptor, &chunk, min(count - data.count, chunk.count), MSG_DONTWAIT)
            if received > 0 {
                data.append(contentsOf: chunk[..<received])
                pause = .milliseconds(1)
                continue
            }
            let code = errno
            if received == 0 || code == ECONNRESET { throw TransportError.disconnected }
            if code == EINTR { continue }
            guard code == EAGAIN else { throw TransportError.system("recv", code) }
            guard ContinuousClock.now < deadline else { throw TransportError.timeout }
            try await Task.sleep(for: pause)
            pause = min(pause * 2, .milliseconds(20))
        }
        return data
    }
}
