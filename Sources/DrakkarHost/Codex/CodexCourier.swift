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

    let processes: any ProcessRunner
    let sockets: CodexSockets
    let pane: String
    let session: String
    var log: DrakkarLog?

    func hand(_ text: String) async -> Bool {
        guard
            let program = try? String(
                contentsOf: URL(filePath: sockets.path(of: .program, ofPane: pane)),
                encoding: .utf8
            )
        else { return false }
        let request = ProcessRequest(
            executable: program,
            arguments: [
                "queue", "--remote", "unix://\(sockets.path(forPane: pane))", "--thread", session, "--message=\(text)",
            ],
            timeout: Self.timeout
        )
        do {
            let result = try await processes.run(request)
            if !result.succeeded { log?.error("Codex took no message", detail: result.stderrText) }
            return result.succeeded
        } catch {
            log?.error("Codex took no message", error: error)
            return false
        }
    }
}
