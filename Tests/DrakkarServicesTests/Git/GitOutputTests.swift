import DrakkarCore
import Foundation
import Testing

@testable import DrakkarServices

@Suite("GitOutput")
struct GitOutputTests {
    private func data(_ text: String) -> Data { Data(text.utf8) }

    @Test("Refs: local, remote, annotated tag peeled, current branch; origin/HEAD skipped")
    func refs() {
        let output = [
            "refs/heads/main\u{1f}aaa\u{1f}\u{1f}origin/main\u{1f}*\u{1f}100",
            "refs/heads/feature/x\u{1f}bbb\u{1f}\u{1f}\u{1f} \u{1f}200",
            "refs/remotes/origin/HEAD\u{1f}aaa\u{1f}\u{1f}\u{1f} \u{1f}100",
            "refs/remotes/origin/main\u{1f}aaa\u{1f}\u{1f}\u{1f} \u{1f}100",
            "refs/tags/v1\u{1f}tagobject\u{1f}ccc\u{1f}\u{1f} \u{1f}300",
            "",
        ].joined(separator: "\n")
        let refs = GitOutput.refs(data(output))
        #expect(refs.map(\.name) == ["main", "feature/x", "origin/main", "v1"])
        #expect(refs.map(\.kind) == [.local, .local, .remote, .tag])
        #expect(refs[0].isCurrent && refs[0].upstream == "origin/main")
        #expect(refs[3].target == "ccc")
        #expect(refs[1].date == Date(timeIntervalSince1970: 200))
    }

    @Test("Push porcelain: fetch first, stale lease, remote hook, success")
    func pushRejection() {
        func rejection(_ line: String) -> PushRejection? {
            GitOutput.pushRejection(data("To /remote\n\(line)\nDone\n"))
        }
        #expect(rejection("!\tHEAD:refs/heads/main\t[rejected] (fetch first)") == .needsUpdate)
        #expect(rejection("!\tHEAD:refs/heads/main\t[rejected] (stale info)") == .staleLease)
        #expect(
            rejection("!\tHEAD:refs/heads/main\t[remote rejected] (protected branch)")
                == .remote(reason: "protected branch")
        )
        #expect(rejection(" \trefs/heads/main:refs/heads/main\t7c6604b..24f34e3") == nil)
    }

    @Test("Log arguments: Core's format, filters, all branches without the stash, paths after --")
    func logArguments() {
        let since = Date(timeIntervalSince1970: 100)
        let query = LogQuery(scope: .all, author: "deno", since: since, paths: ["src"], limit: 50, skip: 10)
        let arguments = CLIGitClient.logArguments(query)
        #expect(arguments.starts(with: ["log"] + GitParser.logArguments))
        #expect(
            Array(arguments.dropFirst(1 + GitParser.logArguments.count)) == [
                "--no-show-signature", "--no-color", "--max-count=50", "--skip=10", "--fixed-strings",
                "--author=deno", "--since=@100", "--exclude=refs/stash", "--all", "--", "src",
            ]
        )
    }
}
