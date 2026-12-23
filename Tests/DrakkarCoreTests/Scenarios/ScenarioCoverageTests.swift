#if DEBUG
import DrakkarCore
import Testing

private let scenarios: [(name: String, paths: ScenarioPaths)] = [
    ("branch-switch", ScenarioPaths("Sources/DrakkarUI/Git/", "Sources/DrakkarState/Git/CheckoutStore.swift")),
    ("review-rollback", ScenarioPaths("Sources/DrakkarUI/Review/", "Sources/DrakkarUI/Diff/")),
    ("merge-tool", ScenarioPaths("Sources/DrakkarUI/Diff/", "Sources/DrakkarUI/Files/MergeEditor.swift")),
]
private let shared = ScenarioPaths("Sources/DrakkarUI/Components/PopupMenu.swift", "Sources/Drakkar/Debug/Scenarios/")

private func plan(_ changed: String...) -> ScenarioPlan {
    ScenarioPlan(changed: changed, scenarios: scenarios, shared: shared)
}

@Test("A folder covers the files under it, a file only itself")
func coveragePrefixes() {
    let paths = ScenarioPaths("Sources/DrakkarUI/Git/", "Sources/DrakkarUI/Window/TitleBarView.swift")
    #expect(paths.entry(covering: "Sources/DrakkarUI/Git/CommitDialog.swift") == "Sources/DrakkarUI/Git/")
    #expect(paths.entry(covering: "Sources/DrakkarUI/Window/TitleBarView.swift") != nil)
    #expect(paths.entry(covering: "Sources/DrakkarUI/GitLog.swift") == nil)
    #expect(paths.entry(covering: "Sources/DrakkarUI/Window/TitleBarView.swift.orig") == nil)
}

@Test("Groups add their entries once, after the scenario's own")
func coverageGroups() {
    let paths = ScenarioPaths("a/", "b.swift").adding(["b.swift", "c/"], ["c/", "d.swift"])
    #expect(paths.entries == ["a/", "b.swift", "c/", "d.swift"])
}

@Test("A changed file runs the scenarios that cover it, in catalog order, with the files as the reason")
func coverageMatches() {
    let result = plan("Sources/DrakkarUI/Diff/DiffView.swift", "Sources/DrakkarUI/Review/ReviewView.swift")
    #expect(result.picks.map(\.name) == ["review-rollback", "merge-tool"])
    #expect(
        result.lines == [
            "run\treview-rollback\tSources/DrakkarUI/Diff/DiffView.swift and 1 more",
            "run\tmerge-tool\tSources/DrakkarUI/Diff/DiffView.swift",
        ]
    )
}

@Test("A changed shared file runs every scenario")
func coverageShared() {
    let result = plan("Sources/DrakkarUI/Components/PopupMenu.swift", "Sources/DrakkarUI/Git/GitViews.swift")
    #expect(result.picks.map(\.name) == ["branch-switch", "review-rollback", "merge-tool"])
    #expect(result.shared == ["Sources/DrakkarUI/Components/PopupMenu.swift"])
    #expect(result.lines.first == "run\tbranch-switch\tshared Sources/DrakkarUI/Components/PopupMenu.swift")
}

@Test("Changes outside the app code run nothing and say which areas changed")
func coverageCoreOnly() {
    let result = plan(
        "Sources/DrakkarCore/Git/Porcelain.swift",
        "Sources/DrakkarServices/Git/Git.swift",
        "Tests/DrakkarCoreTests/Git/PorcelainTests.swift",
        "docs/notes.md",
        "Sources/DrakkarCore/Review/Hunk.swift"
    )
    #expect(result.picks.isEmpty)
    #expect(result.notCovered.isEmpty)
    #expect(result.lines == ["none\tonly DrakkarCore, DrakkarServices, Tests, docs changed, which no scenario checks"])
    #expect(plan().lines == ["none\tnothing changed"])
}

@Test("The model is app code: a changed model file no scenario covers is reported")
func coverageModel() {
    let result = plan("Sources/DrakkarModel/Git/StatusParser.swift")
    #expect(result.notCovered == ["Sources/DrakkarModel/Git/StatusParser.swift"])
}

@Test("A snapshot harness is not app code to cover; a file in a folder under the harnesses still is")
func coverageHarness() {
    let harness = plan("Sources/Drakkar/Debug/WindowHarness.swift")
    #expect(harness.notCovered.isEmpty)
    #expect(harness.lines == ["none\tonly the snapshot harnesses changed, which no scenario checks"])
    let probe = plan("Sources/Drakkar/Debug/Fixtures/Sample.swift")
    #expect(probe.notCovered == ["Sources/Drakkar/Debug/Fixtures/Sample.swift"])
}

@Test("App code no scenario covers is reported, and does not stop the others")
func coverageNotCovered() {
    let alone = plan("Sources/DrakkarState/Sessions/SessionList.swift")
    #expect(alone.notCovered == ["Sources/DrakkarState/Sessions/SessionList.swift"])
    #expect(
        alone.lines == [
            "not covered: Sources/DrakkarState/Sessions/SessionList.swift",
            "none\tno scenario covers the changed app code",
        ]
    )
    let mixed = plan("Sources/DrakkarState/Sessions/SessionList.swift", "Sources/DrakkarUI/Git/GitViews.swift")
    #expect(mixed.picks.map(\.name) == ["branch-switch"])
    #expect(mixed.picks.first?.files == ["Sources/DrakkarUI/Git/GitViews.swift"])
    #expect(mixed.lines.last == "not covered: Sources/DrakkarState/Sessions/SessionList.swift")
}

@Test("Deleted app code no scenario covers is not reported; a folder that held it still runs its scenarios")
func coverageGone() {
    let gone: Set = ["Sources/DrakkarUI/Window/OldStack.swift", "Sources/DrakkarUI/Diff/OldDiff.swift"]
    let result = ScenarioPlan(changed: Array(gone), scenarios: scenarios, shared: shared, gone: gone)
    #expect(result.notCovered.isEmpty)
    #expect(result.picks.map(\.name) == ["review-rollback", "merge-tool"])
    #expect(result.outside == ["Sources/DrakkarUI/Window/OldStack.swift"])
}

@Test("A file of a run that goes by name only is neither run nor reported as not covered")
func coverageManual() {
    let tool = ScenarioPaths("Sources/Drakkar/SiteShots.swift", "Scripts/site_shots.sh")
    let changed = ["Sources/Drakkar/SiteShots.swift", "Sources/DrakkarUI/Git/GitViews.swift"]
    let result = ScenarioPlan(changed: changed, scenarios: scenarios, shared: shared, manual: [tool])
    #expect(result.notCovered.isEmpty)
    #expect(result.picks.map(\.name) == ["branch-switch"])
    #expect(result.outside == ["Sources/Drakkar/SiteShots.swift"])
}

@Test("A file only unit tests reach is neither run nor reported as not covered")
func coverageUnitTested() {
    let tested = ScenarioPaths("Sources/Drakkar/SparkleUpdater.swift")
    let changed = ["Sources/Drakkar/SparkleUpdater.swift", "Sources/Drakkar/AppLog.swift"]
    let result = ScenarioPlan(changed: changed, scenarios: scenarios, shared: shared, unitTested: tested)
    #expect(result.notCovered == ["Sources/Drakkar/AppLog.swift"])
    #expect(result.outside == ["Sources/Drakkar/SparkleUpdater.swift"])
}

@Test("A quick run takes the main scenarios and those that cover the change, a shared file no more than that")
func coverageQuick() {
    func quick(_ changed: String...) -> [String] {
        ScenarioPlan(changed: changed, scenarios: scenarios, shared: shared, alwaysInQuickRun: ["merge-tool"])
            .picks.map(\.name)
    }
    #expect(quick("Sources/DrakkarUI/Components/PopupMenu.swift") == ["merge-tool"])
    #expect(quick("Sources/DrakkarUI/Git/GitViews.swift") == ["branch-switch", "merge-tool"])
    #expect(quick("Sources/DrakkarServices/Git/Git.swift") == ["merge-tool"])
    #expect(quick("docs/notes.md").isEmpty)
}

@Test("A file listed twice or an empty line counts once")
func coverageDuplicates() {
    let result = plan("Sources/DrakkarUI/Git/GitViews.swift", "", "Sources/DrakkarUI/Git/GitViews.swift")
    #expect(result.picks.map(\.name) == ["branch-switch"])
    #expect(result.picks.first?.files == ["Sources/DrakkarUI/Git/GitViews.swift"])
}
#endif
