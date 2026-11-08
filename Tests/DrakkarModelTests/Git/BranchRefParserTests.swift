import DrakkarModel
import Foundation
import Testing

struct BranchRefParserTests {
    @Test("Local, slashed local, remote, annotated tag peeled, current branch; origin/HEAD skipped")
    func branchRefs() {
        // Shaped like `git for-each-ref` with `branchRefArguments`; fields separated by 0x1F.
        let output = [
            "refs/heads/main\u{1F}aaa\u{1F}\u{1F}origin/main\u{1F}*\u{1F}100",
            "refs/heads/feature/x\u{1F}bbb\u{1F}\u{1F}\u{1F} \u{1F}200",
            "refs/remotes/origin/HEAD\u{1F}aaa\u{1F}\u{1F}\u{1F} \u{1F}100",
            "refs/remotes/origin/main\u{1F}aaa\u{1F}\u{1F}\u{1F} \u{1F}100",
            "refs/tags/v1\u{1F}tagobject\u{1F}ccc\u{1F}\u{1F} \u{1F}300",
            "",
        ].joined(separator: "\n")
        let refs = GitParser.branchRefs(output)
        #expect(refs.map(\.name) == ["main", "feature/x", "origin/main", "v1"])
        #expect(refs.map(\.kind) == [.local, .local, .remote, .tag])
        #expect(refs[0].isCurrent)
        #expect(refs[0].upstream == "origin/main")
        #expect(refs[1].upstream == nil)
        #expect(refs[1].date == Date(timeIntervalSince1970: 200))
        #expect(refs[3].target == "ccc")
        #expect(refs[3].fullName == "refs/tags/v1")
    }

    @Test("Lines with a wrong field count or an unknown namespace are skipped")
    func skipsUnknown() {
        let output = "refs/heads/main\u{1F}aaa\n" + "refs/stash\u{1F}aaa\u{1F}\u{1F}\u{1F} \u{1F}1\n"
        #expect(GitParser.branchRefs(output).isEmpty)
    }
}
