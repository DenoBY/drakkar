import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Hands the conversation of a Codex tab a text of Drakkar: Codex starts a turn with it, after the running one.
///
/// Nothing is typed into the terminal: while Codex asks something there, a letter is an answer.
struct CodexCourier: Sendable {
    private static let timeout = Duration.seconds(20)

    let reach: CodexTabReach
    let pane: String
    let session: String
    let isTurnBeingInterrupted: @Sendable () -> Bool

    func hand(_ text: String) async -> Bool {
        guard await put(text) else { return false }
        await startWhatAnInterruptedTurnHolds()
        return true
    }

    private func startWhatAnInterruptedTurnHolds() async {
        do throws(CodexQuestionError) {
            let link = try await reach.link(toPane: pane)
            defer { link.close() }
            guard try await queue.start(over: link) == .refused, isTurnBeingInterrupted() else { return }
            await queue.rest(over: link)
            _ = try await queue.start(over: link)
        } catch {
            reach.log?.error("Codex was not told to go on with its queue", error: error)
        }
    }

    private var queue: CodexHeldMessages { CodexHeldMessages(reach: reach, pane: pane, session: session) }

    private func put(_ text: String) async -> Bool {
        guard
            let program = try? String(
                contentsOf: URL(filePath: reach.sockets.path(of: .program, ofPane: pane)),
                encoding: .utf8
            )
        else { return false }
        let request = ProcessRequest(
            executable: program,
            arguments: [
                "queue", "--remote", "unix://\(reach.sockets.path(forPane: pane))", "--thread", session,
                "--message=\(text)",
            ],
            timeout: Self.timeout
        )
        do {
            let result = try await reach.processes.run(request)
            if !result.succeeded { reach.log?.error("Codex took no message", detail: result.stderrText) }
            return result.succeeded
        } catch {
            reach.log?.error("Codex took no message", error: error)
            return false
        }
    }
}
