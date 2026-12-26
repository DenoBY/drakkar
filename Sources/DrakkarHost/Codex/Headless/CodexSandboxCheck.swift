import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Whether the machine lets Codex start its sandbox, asked before a run: where Linux forbids user namespaces, Codex
/// starts all the same, each command fails, and the run spends its turn on nothing.
struct CodexSandboxCheck {
    let codex: CodexInstallation
    let frame: CodexRunFrame
    /// The folder the run starts in: Codex takes a `bwrap` of the `PATH` by it.
    let folder: String

    /// An empty `CODEX_HOME` among the run's own `files` keeps the user's settings out, as in a run.
    func pass(environment: [String: String], files: String, processes: any ProcessRunner, stop: ProcessStop?)
        async throws(AgentHeadlessRefusal)
    {
        let home = PathText.appending("sandbox", to: files)
        try HeadlessAgentRuns.makeFolder(home)
        var request = ProcessRequest(
            executable: codex.program,
            arguments: ["sandbox"] + frame.sandboxOptions + ["--", "true"],
            currentDirectory: URL(filePath: folder, directoryHint: .isDirectory),
            environment: environment.merging(["CODEX_HOME": home]) { _, own in own },
            timeout: .seconds(15)
        )
        request.inheritsEnvironment = false
        request.stop = stop
        let result: ProcessResult
        do {
            result = try await processes.run(request)
        } catch {
            throw Self.refusal(ErrorText.of(error))
        }
        guard result.succeeded else { throw Self.refusal(result.stderrText) }
    }

    private static func refusal(_ said: String) -> AgentHeadlessRefusal {
        let last = said.split(whereSeparator: \.isNewline).last.map { " Codex said: \($0)" } ?? ""
        return AgentHeadlessRefusal(
            cause: .noSandbox,
            description: "Codex can't start its sandbox on this server, so Drakkar didn't start it without one. "
                + "Open the server in Settings › Machines and fix Sandbox for commands: it needs bubblewrap and user "
                + "namespaces. Then run it again.\(last)"
        )
    }
}
