//
//  CLICall.swift
//  TrimlyCLIKit
//
//  A command under way. There are two ways to end one early, and they are not
//  the same: ask the app to stop and hear what became of it, or stop listening.
//

/// A command that the app is carrying out. Can be used from any thread.
///
/// It goes on whether or not anybody waits for ``value()``.
public final class CLICall<Output: Sendable>: Sendable {
    private let session: ClientSession<CommandCodec>
    private let task: Task<Result<Output, CLIError>, Never>

    init(session: ClientSession<CommandCodec>, perform: @escaping @Sendable () async throws(CLIError) -> Output) {
        self.session = session
        task = Task {
            do throws(CLIError) {
                return .success(try await perform())
            } catch {
                return .failure(error)
            }
        }
    }

    /// Waits for the end of the command and returns its output. Can be called again.
    ///
    /// Cancelling a task that waits here gives up on the command: the connection is closed, and
    /// everybody who waits gets a ``CLIError`` of the stage ``CLIError/Stage/cancelled``. The app
    /// is told to stop too, but nobody learns whether it had finished. To know, call
    /// ``requestCancellation()`` and go on waiting.
    public func value() async throws(CLIError) -> Output {
        let result = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        return try result.get()
    }

    /// Asks the app to stop, and returns at once. ``value()`` then says how the command ended:
    /// with a ``CLIError`` of the stage ``CLIError/Stage/cancelled``, with an error of its own, or
    /// with its output if it was too late to stop. The app is asked only once, and not at all
    /// after the command has ended.
    public func requestCancellation() {
        session.cancel()
    }
}
