import AppKit
import DrakkarHost
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("The diff of a branch the folder is not on")
struct ReviewSwapDiffTests {
    private static let feature = "feature/export-csv"

    private func text(_ changed: Int) -> String {
        var lines = (1...200).map { "step(\($0))" }
        lines[changed - 1] = "export()"
        return lines.joined(separator: "\n") + "\n"
    }

    @Test("A commit to the branch while a note is written keeps the editor, its keyboard and the open folds")
    func keepsEditor() async throws {
        let repository = try await TempRepository()
        try repository.write("app.py", text(1))
        _ = try await repository.commitAll("Start")
        _ = try await repository.git("switch", "--quiet", "-c", Self.feature)
        try repository.write("app.py", text(100))
        _ = try await repository.commitAll("Export")
        _ = try await repository.git("switch", "--quiet", "main")
        let bench = try BenchProject(name: "shop", existing: repository.url, app: BenchProject.app)
        defer { try? FileManager.default.removeItem(at: bench.base) }
        await bench.store.refreshRepository()
        await bench.store.refreshGit()
        let center = ReviewCenter(
            services: ReviewServices(
                trash: { _, _ in },
                readFile: { _, _ in nil },
                fileSize: { _, _ in nil },
                rollBackBlocks: { _ in .changedOnDisk },
                details: bench.git
            ),
            app: bench.app
        )
        let review = center.store(for: bench.store)
        review.review(against: Self.feature, in: bench.store)
        #expect(await eventually { !review.isLoading })
        review.swapSides()
        #expect(await eventually { !review.isLoading && review.files.count == 1 })
        review.select("app.py", keeps: true)
        let tab = try #require(bench.store.activeTab)
        let actions = ReviewActions(
            finishItems: { _, _ in (MenuItem("Merge") {}, MenuItem("Push") {}) },
            delete: { _ in },
            openFile: { _, _ in }
        )
        let view = ReviewDiffTabView(
            tab: tab,
            screen: ReviewScreen(store: review, project: bench.store, actions: actions)
        )
        let window = OffscreenWindow(size: NSSize(width: 800, height: 500))
        view.frame = NSRect(x: 0, y: 0, width: 800, height: 500)
        window.contentView?.addSubview(view)
        #expect(await eventually { view.shownSelection?.newFileLines != nil })
        view.layoutSubtreeIfNeeded()
        let folded = view.diffView.rows.count
        view.diffView.expandFold(gap: 1)
        let opened = view.diffView.rows.count
        #expect(opened > folded)
        view.beginEditing(.new(100), note: nil, rowText: "export()")
        let editor = try #require(view.noteViews[.new(100)] as? NoteEditorView)
        editor.focus()
        #expect(await eventually { (window.firstResponder as? NSView)?.isDescendant(of: editor) == true })
        let before = view.shownSelection?.commit

        _ = try await repository.git("switch", "--quiet", Self.feature)
        try repository.write("app.py", text(101))
        _ = try await repository.commitAll("Move it")
        _ = try await repository.git("switch", "--quiet", "main")
        review.reload()
        #expect(await eventually { view.shownSelection?.commit != before })

        #expect(view.editing != nil)
        #expect(view.noteViews.values.contains { $0 === editor })
        #expect((window.firstResponder as? NSView)?.isDescendant(of: editor) == true)
        #expect(view.diffView.rows.count == opened)
    }
}
