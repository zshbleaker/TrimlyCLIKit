//
//  RequestStream.swift
//  TrimlyCLIKit
//
//  What goes over a connection from the request on: progress out, the tool's
//  cancel in, and the reply last.
//
//  While the handler runs, the connection is watched. The one thing a tool may
//  send now is a cancel for this request, and the app decides what it means.
//  Anything else (the end of the stream, another id, a stray message) means that
//  nobody is waiting: the handler's task is cancelled and nothing more is sent.
//
//  Progress goes out on its own task, which waits for the tool as long as the
//  handler runs. A write cannot be taken back, so the only way to give up on one
//  is to close the connection, and that would cancel the work of a tool that is
//  merely stopped (Ctrl-Z) or reads slowly. Once the handler has returned, the
//  reply waits for the write in flight for a limited time only.
//

import Foundation

struct RequestStream<Codec: ExchangeCodec>: Sendable {
    let codec: Codec
    let connection: FramedConnection
    let handlers: ExchangeHandlers<Codec>
    var stalledWriteLimit = Limits.stalledWriteLimit
    let onEvent: @Sendable (ServerEvent) -> Void

    /// Runs the handler and sends its reply. Returns when nothing of the request is
    /// left running. The caller closes the connection.
    func serve(_ request: Codec.Request) async {
        let requestID = codec.requestID(of: request)
        let ending = RequestEnding()
        let (progress, sink) = AsyncStream.makeStream(of: Codec.Progress.self, bufferingPolicy: .bufferingNewest(1))
        let context = RequestContext(requestID: requestID, ending: ending, sink: sink)

        let sender = Task { await send(progress, for: requestID) }
        let work = Task { () -> Codec.Reply? in
            let reply = await handlers.handle(request, context)
            return ending.finish() ? reply : nil
        }
        let watcher = Task { await watch(request, id: requestID, ending: ending, work: work) }

        let reply = await work.value
        watcher.cancel()
        sink.finish()
        await finish(sender)
        if let reply { await deliver(reply, for: requestID) }
        // Last: the app may still be deciding about a cancel that came too late,
        // and the reply does not wait for that.
        await watcher.value
    }

    private func watch(
        _ request: Codec.Request, id: UUID, ending: RequestEnding, work: Task<Codec.Reply?, Never>
    ) async {
        while true {
            // Nil: the app itself chose to abandon the request.
            var reason: (any Error)?
            do {
                let payload = try await connection.receive(timeout: Limits.peerWatchLimit)
                if ending.isOver { return }
                if PayloadLimits.accepts(payload), (try? codec.decodeCancel(payload)) == id {
                    let disposition = await handlers.cancel(request)
                    onEvent(.cancelRequested(request: id, disposition))
                    switch disposition {
                    case .handled:
                        continue
                    case .cancelHandler:
                        ending.cancel()
                        work.cancel()
                        continue
                    case .abandon:
                        break
                    }
                } else {
                    reason = ExchangeError.unexpectedClientMessage
                }
            } catch is CancellationError {
                return
            } catch {
                reason = error
            }
            guard ending.abandon() else { return }
            work.cancel()
            connection.close()
            if let reason { onEvent(.connectionEnded(.handler, reason)) }
            return
        }
    }

    private func send(_ progress: AsyncStream<Codec.Progress>, for requestID: UUID) async {
        var sequence = 0
        for await snapshot in progress {
            sequence += 1
            guard let payload = try? codec.encode(progress: snapshot, for: requestID, sequence: sequence),
                  payload.count <= Limits.maximumPayload else { continue }
            do {
                try await connection.send(payload, timeout: nil)
            } catch {
                return
            }
        }
    }

    /// Waits for the progress still being written, and drops the connection when the
    /// tool does not take it.
    private func finish(_ sender: Task<Void, Never>) async {
        let deadline = Task {
            try await Task.sleep(for: stalledWriteLimit)
            connection.close()
        }
        await sender.value
        deadline.cancel()
        _ = await deadline.result
    }

    private func deliver(_ reply: Codec.Reply, for requestID: UUID) async {
        do {
            var payload = try codec.encode(reply: reply)
            let isTooLarge = payload.count > Limits.maximumPayload
            if isTooLarge {
                // Sending it would fail, and the tool would only see a closed
                // connection.
                payload = try codec.encode(reply: codec.oversizedReply(
                    for: requestID, bytes: payload.count, limit: Limits.maximumPayload
                ))
            }
            try await connection.send(payload)
            onEvent(.replySent(request: requestID, replaced: isTooLarge))
        } catch {
            onEvent(.replyNotSent(request: requestID, error))
        }
    }
}
