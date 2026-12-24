//
//  FramedConnection.swift
//  TrimlyCLIKit
//
//  One framed connection on the socket.
//
//  Nothing here blocks a thread: the descriptor is nonblocking and driven by
//  `DispatchIO` (stream) on a private serial queue; callers `await` frames and
//  writes through continuations, each with an absolute deadline. Neither the
//  main actor nor the cooperative pool ever sits in `read` or `write`.
//
//  Buffering is bounded. Reads follow one another for the connection's whole
//  life, feeding a `FrameDecoder`; whole frames wait in a FIFO until someone
//  receives them. When nobody does, the connection fails or stops reading
//  rather than grow, see `Overflow`.
//
//  A failure is terminal and ordered: frames that arrived before it are still
//  handed out, then every receive gets the failure.
//

import Darwin
import Dispatch
import Foundation
import Synchronization

final class FramedConnection: Sendable {
    /// The connected socket. Owned by this connection: closed by `close()`
    /// or deinit, never by the caller.
    let descriptor: Int32

    private let overflow: Overflow
    private let queue: DispatchQueue
    private let channel: DispatchIO
    private let state = Mutex(State())

    private struct State {
        var decoder = FrameDecoder()
        /// Whole frames not yet received, oldest first.
        var frames: [Data] = []
        /// What `frames` took on the wire, headers included.
        var bufferedBytes = 0
        /// Bytes of the read under way that have arrived.
        var readBytes = 0
        /// No read is under way, because the buffer was full when the last one ended.
        var isPaused = false
        /// Set once; every receive after the queued frames gets it.
        var failure: TransportError?
        var channelClosed = false
        var nextTicket: UInt64 = 0
        /// `timer` is the receive's timeout; whoever takes the receiver out
        /// cancels it, so a finished receive leaves nothing scheduled.
        var receivers: [(ticket: UInt64, continuation: CheckedContinuation<Data, any Error>, timer: (any DispatchSourceTimer)?)] = []
        var senders: [UInt64: CheckedContinuation<Void, any Error>] = [:]
        /// Receive timers armed and not yet cancelled.
        var liveReceiveTimers = 0

        mutating func ticket() -> UInt64 {
            nextTicket += 1
            return nextTicket
        }

        /// Whether a connection that pauses has enough. Never while a frame is only begun:
        /// nobody could take anything to make room for the rest of it.
        var isFull: Bool {
            !frames.isEmpty
                && bufferedBytes + decoder.bufferedByteCount > Limits.headerLength + Limits.maximumPayload
        }

        mutating func queue(_ frame: Data) {
            frames.append(frame)
            bufferedBytes += Limits.headerLength + frame.count
        }

        mutating func takeFrame() -> Data {
            let frame = frames.removeFirst()
            bufferedBytes -= Limits.headerLength + frame.count
            return frame
        }
    }

    private typealias Resumption = @Sendable () -> Void

    /// What to do when more arrives than anybody receives.
    enum Overflow: Sendable {
        /// Fail. For the app: a tool has no reason to send that much, and the app must
        /// notice at any time that it has hung up.
        case fail
        /// Stop reading until there is room again, so that the other end has to wait.
        /// For the tool: the app may report more than a slow terminal can show. The end
        /// of the stream is only noticed after what came before it.
        case pause
    }

    init(descriptor: Int32, whenFull overflow: Overflow = .fail) {
        self.descriptor = descriptor
        self.overflow = overflow
        // DispatchIO also makes stream descriptors nonblocking; say so anyway.
        try? UnixSocket.setNonBlocking(descriptor)
        let queue = DispatchQueue(label: "TrimlyCLIKit.connection")
        self.queue = queue
        channel = DispatchIO(type: .stream, fileDescriptor: descriptor, queue: queue) { _ in
            Darwin.close(descriptor)
        }
        channel.setLimit(lowWater: 1)
        channel.setLimit(highWater: Limits.readChunk)
        readMore()
    }

    deinit {
        close()
    }

    // MARK: Sending

    /// Frames `payload` and writes all of it. `.disconnected` when the peer
    /// is gone; on `.timeout` or cancellation the connection is closed, since
    /// half a frame may already be on the wire. A write cannot be taken back
    /// once started, so a caller that must not lose the connection to a slow
    /// reader passes a nil `timeout` and bounds the wait some other way.
    func send(_ payload: Data, timeout: Duration? = Limits.sendTimeout) async throws {
        let frame: Data
        do {
            frame = try Frame.encode(payload)
        } catch {
            throw TransportError.frame(error)
        }
        let bytes = frame.withUnsafeBytes { DispatchData(bytes: $0) }
        let ticket = state.withLock { $0.ticket() }

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let refusal: (any Error)? = state.withLock { state in
                    if Task.isCancelled { return CancellationError() }
                    if state.channelClosed { return TransportError.disconnected }
                    state.senders[ticket] = continuation
                    return nil
                }
                if let refusal {
                    continuation.resume(throwing: refusal)
                    return
                }
                channel.write(offset: 0, data: bytes, queue: queue) { [weak self] done, _, code in
                    guard done, let self else { return }
                    if code == 0 {
                        self.finishSend(ticket, with: nil)
                    } else {
                        self.finishSend(ticket, with: Self.transportError(code, operation: "write"))
                    }
                }
                if let timeout {
                    queue.asyncAfter(deadline: Self.deadline(after: timeout)) { [weak self] in
                        guard let self, self.finishSend(ticket, with: TransportError.timeout) else { return }
                        self.close()
                    }
                }
            }
        } onCancel: {
            if finishSend(ticket, with: CancellationError()) { close() }
        }
    }

    /// Resumes the sender once; false when it was already resumed.
    @discardableResult
    private func finishSend(_ ticket: UInt64, with error: (any Error)?) -> Bool {
        guard let continuation = state.withLock({ $0.senders.removeValue(forKey: ticket) }) else { return false }
        if let error {
            continuation.resume(throwing: error)
        } else {
            continuation.resume()
        }
        return true
    }

    // MARK: Receiving

    /// The next whole frame's payload. `.timeout` leaves the connection
    /// usable; `.disconnected`, `.frame` and `.system` are terminal.
    ///
    /// The timeout is a one-shot timer that ends with the receive: a receive
    /// that waits "forever" (a disconnect watcher) must not keep a timer, and
    /// through it this connection's queue, alive for the length of the timeout
    /// after the connection is gone.
    func receive(timeout: Duration) async throws -> Data {
        let ticket = state.withLock { $0.ticket() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, any Error>) in
                var armed: (any DispatchSourceTimer)?
                var hasRoomAgain = false
                let immediate: Result<Data, any Error>? = state.withLock { state in
                    if Task.isCancelled { return .failure(CancellationError()) }
                    if state.receivers.isEmpty, !state.frames.isEmpty {
                        let frame = state.takeFrame()
                        if state.isPaused, !state.isFull {
                            state.isPaused = false
                            hasRoomAgain = true
                        }
                        return .success(frame)
                    }
                    if state.receivers.isEmpty, let failure = state.failure {
                        return .failure(failure)
                    }
                    let timer = DispatchSource.makeTimerSource(queue: queue)
                    timer.schedule(deadline: Self.deadline(after: timeout))
                    timer.setEventHandler { [weak self] in
                        self?.abandonReceive(ticket, with: TransportError.timeout)
                    }
                    timer.setCancelHandler { [weak self] in
                        self?.state.withLock { $0.liveReceiveTimers -= 1 }
                    }
                    state.liveReceiveTimers += 1
                    armed = timer
                    state.receivers.append((ticket, continuation, timer))
                    return nil
                }
                if hasRoomAgain { readMore() }
                if let immediate {
                    continuation.resume(with: immediate)
                    return
                }
                // Activated outside the lock; if the receive already ended, its
                // timer was cancelled and activating it only retires it.
                armed?.activate()
            }
        } onCancel: {
            abandonReceive(ticket, with: CancellationError())
        }
    }

    private func abandonReceive(_ ticket: UInt64, with error: any Error) {
        let taken = state.withLock { state -> (continuation: CheckedContinuation<Data, any Error>, timer: (any DispatchSourceTimer)?)? in
            guard let index = state.receivers.firstIndex(where: { $0.ticket == ticket }) else { return nil }
            let receiver = state.receivers.remove(at: index)
            return (receiver.continuation, receiver.timer)
        }
        taken?.timer?.cancel()
        taken?.continuation.resume(throwing: error)
    }

    /// What is waiting to be received, headers and an unfinished frame included.
    var bufferedBytes: Int { state.withLock { $0.bufferedBytes + $0.decoder.bufferedByteCount } }

    /// Receive timeouts armed and not yet cancelled: one per waiting receive,
    /// and none once it ended (a cancel completes asynchronously on the queue).
    var liveReceiveTimers: Int { state.withLock { $0.liveReceiveTimers } }

    // MARK: Closing

    /// Idempotent. Pending receives get `.disconnected`; a write in flight is
    /// cancelled (also `.disconnected`).
    func close() {
        let resumptions = state.withLock { state -> [Resumption] in
            if state.failure == nil { state.failure = .disconnected }
            state.frames.removeAll()
            state.bufferedBytes = 0
            return Self.drain(&state)
        }
        closeChannel()
        resumptions.forEach { $0() }
    }

    private func closeChannel() {
        let alreadyClosed = state.withLock { state -> Bool in
            defer { state.channelClosed = true }
            return state.channelClosed
        }
        guard !alreadyClosed else { return }
        channel.close(flags: .stop)
    }

    // MARK: Reading

    /// Starts the next read. There is never more than one.
    private func readMore() {
        state.withLock { $0.readBytes = 0 }
        channel.read(offset: 0, length: Limits.readChunk, queue: queue) { [weak self] done, data, code in
            guard let self else { return }
            if let data, !data.isEmpty {
                self.ingest(data)
            }
            guard done else { return }
            if code == 0, self.state.withLock({ $0.readBytes }) == Limits.readChunk {
                self.readEnded()
                return
            }
            // 0: the stream ended before the read had all it asked for. ECANCELED: we
            // closed the channel.
            let failure: TransportError = code == 0 || code == ECANCELED
                ? .disconnected
                : Self.transportError(code, operation: "read")
            self.fail(failure, closing: code != 0)
        }
    }

    /// A read got all it asked for: there may be more.
    private func readEnded() {
        let goesOn = state.withLock { state in
            guard state.failure == nil else { return false }
            state.isPaused = overflow == .pause && state.isFull
            return !state.isPaused
        }
        if goesOn { readMore() }
    }

    private func ingest(_ data: DispatchData) {
        var chunk = Data(capacity: data.count)
        data.enumerateBytes { buffer, _, _ in chunk.append(buffer) }

        var protocolFailure = false
        let resumptions = state.withLock { state -> [Resumption] in
            state.readBytes += chunk.count
            guard state.failure == nil else { return [] }
            state.decoder.append(chunk)
            do {
                while let frame = try state.decoder.nextFrame() {
                    state.queue(frame)
                }
            } catch let error as FrameError {
                state.failure = .frame(error)
            } catch {
                state.failure = .frame(.truncated)
            }
            if state.failure == nil,
               state.bufferedBytes + state.decoder.bufferedByteCount > Limits.maximumBufferedBytes {
                state.failure = .system("receive buffer", ENOBUFS)
            }
            protocolFailure = state.failure != nil
            return Self.drain(&state)
        }
        if protocolFailure { closeChannel() }
        resumptions.forEach { $0() }
    }

    private func fail(_ failure: TransportError, closing: Bool) {
        let resumptions = state.withLock { state -> [Resumption] in
            if state.failure == nil { state.failure = failure }
            return Self.drain(&state)
        }
        if closing { closeChannel() }
        resumptions.forEach { $0() }
    }

    /// Hands queued frames to waiting receivers in order, then the failure to
    /// whoever is still waiting. Resumed by the caller outside the lock.
    private static func drain(_ state: inout State) -> [Resumption] {
        var resumptions: [Resumption] = []
        while !state.receivers.isEmpty {
            if !state.frames.isEmpty {
                let frame = state.takeFrame()
                let (_, continuation, timer) = state.receivers.removeFirst()
                resumptions.append { timer?.cancel(); continuation.resume(returning: frame) }
            } else if let failure = state.failure {
                let (_, continuation, timer) = state.receivers.removeFirst()
                resumptions.append { timer?.cancel(); continuation.resume(throwing: failure) }
            } else {
                break
            }
        }
        return resumptions
    }

    // MARK: Helpers

    private static func transportError(_ code: Int32, operation: String) -> TransportError {
        switch code {
        case ECANCELED, EPIPE, ECONNRESET, ENOTCONN, EBADF: .disconnected
        default: .system(operation, code)
        }
    }

    static func deadline(after duration: Duration) -> DispatchTime {
        let (seconds, attoseconds) = duration.components
        guard seconds >= 0 else { return .now() }
        // Clamp: a "forever" timeout must not overflow the nanosecond count.
        let cappedSeconds = min(seconds, 365 * 24 * 3600)
        let nanoseconds = cappedSeconds * 1_000_000_000 + attoseconds / 1_000_000_000
        return .now() + .nanoseconds(Int(nanoseconds))
    }
}
