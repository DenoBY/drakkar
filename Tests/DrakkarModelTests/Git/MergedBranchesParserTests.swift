import DrakkarModel
import Foundation
import Testing

struct MergedBranchesParserTests {
    @Test("Branches HEAD holds come by short name, slashes kept; other refs are skipped")
    func intoHead() {
        let output = "refs/heads/main\nrefs/heads/feature/x\nrefs/remotes/origin/main\nrefs/heads/\n\n"
        #expect(GitParser.mergedIntoHead(output) == ["main", "feature/x"])
    }

    @Test("An upstream in sync or ahead of its branch holds it; behind it, gone or missing, it does not")
    func intoUpstream() {
        let lines = [
            "refs/heads/main\u{1F}refs/remotes/origin/main\u{1F}=",
            "refs/heads/behind\u{1F}refs/remotes/origin/behind\u{1F}<",
            "refs/heads/ahead\u{1F}refs/remotes/origin/ahead\u{1F}>",
            "refs/heads/diverged\u{1F}refs/remotes/origin/diverged\u{1F}<>",
            "refs/heads/gone\u{1F}refs/remotes/origin/gone\u{1F}",
            "refs/heads/lonely\u{1F}\u{1F}",
            "refs/heads/local\u{1F}refs/heads/main\u{1F}=",
            "garbage",
        ]
        #expect(
            GitParser.mergedIntoUpstream(lines.joined(separator: "\n") + "\n") == [
                "main": "refs/remotes/origin/main", "behind": "refs/remotes/origin/behind", "local": "refs/heads/main",
            ]
        )
    }

    @Test("A branch merged only into its upstream is not merged once that upstream is deleted too")
    func isMerged() {
        let merged = MergedBranches(
            intoHead: ["old"],
            intoUpstream: ["old": "refs/remotes/origin/old", "x": "refs/remotes/origin/x"]
        )
        #expect(merged.isMerged("old", deleting: ["refs/remotes/origin/old"]))
        #expect(merged.isMerged("x", deleting: ["refs/heads/x"]))
        #expect(!merged.isMerged("x", deleting: ["refs/heads/x", "refs/remotes/origin/x"]))
        #expect(!merged.isMerged("other", deleting: []))
    }
}
