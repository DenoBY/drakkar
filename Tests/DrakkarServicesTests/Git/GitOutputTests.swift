import DrakkarModel
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarServices

@Suite("Git arguments")
struct GitOutputTests {
    @Test("Log arguments: Core's format, filters, all branches without the stash, literal paths after --")
    func logArguments() {
        let since = Date(timeIntervalSince1970: 100)
        let query = LogQuery(scope: .all, author: "deno", since: since, paths: ["src"], limit: 50, skip: 10)
        let arguments = CLIGitClient.logArguments(query)
        #expect(arguments.starts(with: ["log"] + GitParser.logArguments))
        #expect(
            Array(arguments.dropFirst(1 + GitParser.logArguments.count)) == [
                "--no-show-signature", "--no-color", "--max-count=50", "--skip=10", "--fixed-strings",
                "--author=deno", "--since=@100", "--exclude=refs/stash", "--all", "--", ":(literal)src",
            ]
        )
    }
}
