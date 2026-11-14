import DrakkarModel
import DrakkarServices
import Foundation
import Synchronization

/// The system runner that runs a step of a test right before one git command it waits for, once: another
/// tool or a click landing between two steps of the app.
nonisolated final class SteppingInRunner: ProcessRunner {
    /// What runs before the command, given its request.
    typealias Step = @Sendable (ProcessRequest) async -> Void
    /// Tells the command waited for by its request and its arguments from the subcommand on.
    typealias Match = @Sendable (ProcessRequest, [String]) -> Bool

    let inner: SystemProcessRunner
    private let armed = Mutex<(match: Match, step: Step)?>(nil)

    init(environment: [String: String]) {
        inner = SystemProcessRunner(environment: environment)
    }

    /// Runs `step` before the next git command `match` accepts.
    func stepIn(before match: @escaping Match, step: @escaping Step) {
        armed.withLock { $0 = (match, step) }
    }

    func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
        guard request.executable == "git", let step = take(request) else { return inner.stream(request) }
        let inner = inner
        return AsyncThrowingStream { continuation in
            let task = Task {
                await step(request)
                do {
                    for try await event in inner.stream(request) { continuation.yield(event) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The git subcommand of `request` and its arguments, without the `-c name=value` options put first.
    static func subcommand(of request: ProcessRequest) -> [String] {
        var arguments = request.arguments[...]
        while arguments.first == "-c", arguments.count >= 2 { arguments = arguments.dropFirst(2) }
        return Array(arguments)
    }

    /// True when `request` runs in `folder`.
    static func runs(_ request: ProcessRequest, in folder: URL) -> Bool {
        request.currentDirectory.map(path) == path(folder)
    }

    /// The step for `request` when it is the command waited for, taken so that it runs once.
    private func take(_ request: ProcessRequest) -> Step? {
        armed.withLock { armed in
            guard let waiting = armed, waiting.match(request, Self.subcommand(of: request)) else { return nil }
            armed = nil
            return waiting.step
        }
    }

    private static func path(_ url: URL) -> String {
        var path = url.resolvingSymlinksInPath().path(percentEncoded: false)
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }
}
