import DrakkarModel
import Foundation
import Testing

struct StashParserTests {
    @Test("log -z --walk-reflogs: only a merge's entries, each at its stash@{n}, whatever the branch")
    func mergeStashes() {
        let output =
            "1111111111111111111111111111111111111111 On main: my draft\0"
            + "2222222222222222222222222222222222222222 On main: Drakkar: before merging feature/form\0"
            + "3333333333333333333333333333333333333333 WIP on main: 9e4c830 init\0"
            + "garbage\0"
            + "4444444444444444444444444444444444444444 On (no branch): Drakkar: before merging fix/a b\0"
        #expect(
            GitParser.mergeStashes(output) == [
                MergeStash(index: 1, commit: String(repeating: "2", count: 40), merged: "feature/form"),
                MergeStash(index: 4, commit: String(repeating: "4", count: 40), merged: "fix/a b"),
            ]
        )
        #expect(GitParser.mergeStashes("").isEmpty)
    }
}
