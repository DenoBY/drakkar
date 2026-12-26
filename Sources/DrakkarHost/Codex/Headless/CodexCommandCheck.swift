import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The command line that answers for a call of a run with the commands `allowed`: it reads the call from stdin and
/// refuses it with status 2, the reason in stderr.
package typealias CodexCommandChecking = @Sendable (_ allowed: [String]) -> [String]

/// The hook that asks ``CodexCommandGate`` before each call of a run.
///
/// Codex skips a hook it does not trust without a word, and trusts one by the hash it tells itself.
struct CodexCommandCheck {
    private static let source = "/<session-flags>/"
    private static let seconds = 10

    let program: [String]

    private var hook: [String] {
        let command = CodexConfig.text(program.map(ShellQuote.word).joined(separator: " "))
        return CodexConfig.option(
            "hooks.PreToolUse",
            #"[{hooks=[{type="command",command=\#(command),timeout=\#(Self.seconds),onFailure="block"}]}]"#
        )
    }

    /// Returns the options that make `codex` run the hook, after it told that it trusts it.
    func trusted(by codex: CodexProgram, processes: any ProcessRunner) async throws(AgentHeadlessRefusal) -> [String] {
        var asked = codex
        asked.options = hook
        guard let known = try await Self.hook(told: asked, processes) else { throw Self.refusal() }
        let state = "{\(CodexConfig.text(known.key))={trusted_hash=\(CodexConfig.text(known.hash))}}"
        asked.options = hook + CodexConfig.option("hooks.state", state)
        guard try await Self.hook(told: asked, processes)?.isTrusted == true else { throw Self.refusal() }
        return asked.options
    }

    private struct Told {
        var key: String
        var hash: String
        var isTrusted: Bool
    }

    private static func hook(told codex: CodexProgram, _ processes: any ProcessRunner)
        async throws(AgentHeadlessRefusal) -> Told?
    {
        let answer: JSONValue
        do throws(CodexQuestionError) {
            answer = try await codex.answer(to: .hooks, with: processes)
        } catch {
            throw refusal(" " + ErrorText.of(error))
        }
        let hooks = (answer["data"]?.arrayValue ?? []).flatMap { $0["hooks"]?.arrayValue ?? [] }
        return hooks.lazy.compactMap { hook in
            guard let key = hook["key"]?.stringValue, key.hasPrefix(source),
                let hash = hook["currentHash"]?.stringValue
            else { return nil }
            return Told(key: key, hash: hash, isTrusted: hook["trustStatus"]?.stringValue == "trusted")
        }.first
    }

    private static func refusal(_ reason: String = "") -> AgentHeadlessRefusal {
        AgentHeadlessRefusal(
            cause: .filesNotWritten,
            description: "Codex did not take Drakkar's check of commands, so nothing would hold it to the ones this "
                + "automation turned on. Run it again, or turn on any command in its Tools.\(reason)"
        )
    }
}
