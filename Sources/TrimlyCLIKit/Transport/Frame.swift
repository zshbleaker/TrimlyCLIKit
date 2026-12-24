//
//  Frame.swift
//  TrimlyCLIKit
//
//  The wire framing: a 4-byte big-endian length, then that many bytes of
//  UTF-8 JSON.
//
//  A stream read hands over whatever the kernel had (half a frame, two and a
//  half), so `FrameDecoder` buffers and yields whole frames only. A length of
//  zero or past the ceiling is a protocol error, never a reason to allocate:
//  the length field comes from the peer.
//
//  Nothing here knows about sockets.
//

import Foundation

enum Frame {
    static func encode(_ payload: Data) throws(FrameError) -> Data {
        guard (1...Limits.maximumPayload).contains(payload.count) else {
            throw .invalidLength(payload.count)
        }
        var length = UInt32(payload.count).bigEndian
        var frame = withUnsafeBytes(of: &length) { Data($0) }
        frame.append(payload)
        return frame
    }
}

/// Reassembles frames from arbitrary chunks of a byte stream.
struct FrameDecoder: Sendable {
    private var buffer = Data()

    /// Bytes received but not yet returned as a frame.
    var bufferedByteCount: Int { buffer.count }

    mutating func append(_ bytes: Data) {
        buffer.append(bytes)
    }

    /// The next whole frame's payload, or nil until one has arrived. Throws on
    /// a length the protocol does not allow; the connection is then unusable.
    mutating func nextFrame() throws(FrameError) -> Data? {
        guard buffer.count >= Limits.headerLength else { return nil }
        let start = buffer.startIndex
        let length = buffer[start..<start + Limits.headerLength]
            .reduce(0) { ($0 << 8) | Int($1) }
        guard (1...Limits.maximumPayload).contains(length) else {
            throw .invalidLength(length)
        }
        let end = start + Limits.headerLength + length
        guard buffer.endIndex >= end else { return nil }
        let payload = Data(buffer[(start + Limits.headerLength)..<end])
        buffer = Data(buffer[end...])
        return payload
    }

    /// The stream ended: anything still buffered is half a frame.
    func finish() throws(FrameError) {
        if !buffer.isEmpty { throw .truncated }
    }
}
