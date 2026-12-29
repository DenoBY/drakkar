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
    private static let endingLimit = Duration.seconds(5)

    let reach: CodexTabReach
    let pane: String
    let session: String
    let isTurnBeingInterrupted: @Sendable () -> Bool

    func hand(_ text: String) async -> Bool {
        guard await queue(text) else { return false }
        await startWhatAnInterruptedTurnHolds()
        return true
    }

    private func startWhatAnInterruptedTurnHolds() async {
        do throws(CodexQuestionError) {
            let link = try await reach.link(toPane: pane)
            defer { link.close() }
            guard try await !starts(over: link), isTurnBeingInterrupted() else { return }
            await rest(over: link)
            _ = try await starts(over: link)
        } catch {
            reach.log?.error("Codex was not told to go on with its queue", error: error)
        }
    }

    private func starts(over link: CodexTabLink) async throws(CodexQuestionError) -> Bool {
        do throws(CodexQuestionError) {
            _ = try await link.ask(.startQueue(of: session))
            return true
        } catch .refused(let reason) {
            reach.log?.debug("Codex goes on with its queue itself", detail: reason)
            return false
        }
    }

    private func rest(over link: CodexTabLink) async {
        _ = await TimeLimit.run(within: Self.endingLimit) { [session] in
            await link.told.contains {
                $0["method"] == "thread/status/changed" && $0["params"]?["threadId"]?.stringValue == session
                    && CodexThreadStatus($0["params"]?["status"])?.isActive == false
            }
        }
    }

    private func queue(_ text: String) async -> Bool {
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
