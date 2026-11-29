import DrakkarModel
import Testing

struct GroupMergeResultTests {
    @Test("A conflict after a project that stayed merged does not say every project is as it was")
    func conflictAfterKept() {
        let result = GroupMergeResult(
            workspace: "feature",
            projects: [
                GroupProjectEnd(project: "api", target: "main", state: .kept("main moved on to 1234567 since")),
                GroupProjectEnd(
                    project: "web",
                    target: "main",
                    state: .conflicted([], withUncommittedChanges: true)
                ),
            ]
        )
        let answer = result.answer(undo: .seconds(600))
        #expect(!answer.contains("every project is as it was"))
        #expect(
            answer.hasPrefix("Not merged: feature stopped; projects merged before were put back where they could be:")
        )
    }

    @Test("A conflict after projects put back says every project is as it was")
    func conflictAfterPutBack() {
        let result = GroupMergeResult(
            workspace: "feature",
            projects: [
                GroupProjectEnd(project: "api", target: "main", state: .putBack),
                GroupProjectEnd(project: "web", target: "main", state: .conflicted([], withUncommittedChanges: false)),
            ]
        )
        #expect(
            result.answer(undo: .seconds(600)).hasPrefix(
                "Not merged: a project of feature can't merge cleanly; every project is as it was:"
            )
        )
    }
}
