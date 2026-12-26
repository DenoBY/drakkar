import DrakkarModel
import Foundation

/// Whether Codex has an account to work with, as Codex itself tells: its `auth.json` is never read.
package enum CodexSignIn {
    private static let limit = Duration.seconds(10)

    package static func ask(_ program: URL, _ runner: any ProcessRunner) async throws -> Bool? {
        let path = program.path(percentEncoded: false)
        let status = ProcessRequest(executable: path, arguments: ["login", "status"], timeout: limit)
        if try await runner.run(status).succeeded { return true }
        var account = ProcessRequest(executable: "/bin/zsh", arguments: ["-f"], timeout: limit)
        account.script = accountScript
        account.environment = ["DRAKKAR_ASKED_CODEX": path]
        return canWork(answer: try await runner.run(account).stdoutText)
    }

    /// Reads the answer to `account/read`: a model provider of the user's own needs no OpenAI account, which
    /// `codex login status` does not know.
    package static func canWork(answer: String) -> Bool? {
        guard let reply = try? JSONDecoder().decode(Reply.self, from: Data(answer.utf8)) else { return nil }
        return reply.result.account != nil || !reply.result.requiresOpenaiAuth
    }

    private struct Reply: Decodable {
        struct Account: Decodable {
            var account: JSONValue?
            var requiresOpenaiAuth: Bool
        }
        var result: Account
    }

    /// Keeps the server's stdin open until it answers: at the end of its input it stops without answering.
    private static let accountScript = #"""
        coproc "$DRAKKAR_ASKED_CODEX" app-server 2>/dev/null
        print -rp -- '{"id":1,"method":"initialize","params":{"clientInfo":{"name":"drakkar","version":"0"}}}'
        print -rp -- '{"method":"initialized"}'
        print -rp -- '{"id":2,"method":"account/read","params":{"refreshToken":false}}'
        while read -rp line; do
          if [[ $line == '{"id":2,'* ]]; then print -r -- "$line"; break; fi
        done
        kill %1 2>/dev/null
        """#
}
