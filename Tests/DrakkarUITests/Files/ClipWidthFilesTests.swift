import AppKit
import DrakkarCore
import DrakkarServices
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("Files lists beside their scroller")
struct ClipWidthFilesTests {
    /// Every view under `view`, depth first.
    private func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    /// The scroll view under `view` whose document holds no scroll view of its own.
    private func innerScroll(in view: NSView) throws -> NSScrollView {
        try #require(
            descendants(of: view).compactMap { $0 as? NSScrollView }.last { scroll in
                !(scroll.documentView.map { descendants(of: $0).contains { $0 is NSScrollView } } ?? true)
            }
        )
    }

    private func filesStore(_ project: BenchProject) -> FilesStore {
        FilesStore(
            project: project.store,
            services: FilesServices(
                files: SystemProjectFiles(runner: SystemProcessRunner()),
                languageServers: { root in
                    LanguageServerPool(
                        repositoryRoot: root.path(percentEncoded: false),
                        locator: LanguageServerLocator.standard()
                    )
                }
            )
        )
    }

    /// Waits until `condition` holds, a few seconds at most.
    private func wait(until condition: () -> Bool) async throws {
        for _ in 0..<500 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func mergeSession(lines: Int) -> MergeSession {
        let base = (0..<lines).map { "line \($0)" }
        var mine = base
        mine[lines / 2] = "mine"
        var session = FilesStore.mergeSession(
            base: base.joined(separator: "\n"),
            mine: mine.joined(separator: "\n"),
            disk: base.joined(separator: "\n"),
            agent: "claude"
        )
        session.choices = [nil]
        session.current = 0
        return session
    }

    @Test("The comparison's rows stay as wide as its clip view, with the scroller and once it hides")
    func comparison() async throws {
        let project = try BenchProject(name: "shop")
        defer { project.remove() }
        let files = filesStore(project)
        let document = EditorDocument(copy: project.root, path: "notes.txt")
        document.merge = mergeSession(lines: 200)
        let view = MergeView(document: document, store: files)
        let window = Bench.window(with: view, size: NSSize(width: 900, height: 400))
        defer { window.close() }
        Bench.settle(window)
        let scroll = try innerScroll(in: view)
        let canvas = try #require(scroll.documentView)
        // The header's line between the sides, over the rows' own.
        let header = try #require(view.subviews.first)
        let divider = try #require(header.subviews.first { $0.frame.width == 1 })
        #expect(scroll.contentSize.width < scroll.frame.width)
        #expect(canvas.frame.width == scroll.contentSize.width)
        #expect(divider.frame.minX == (canvas.bounds.width / 2).rounded())

        document.merge = mergeSession(lines: 3)
        await Bench.drain()
        Bench.settle(window)
        #expect(scroll.contentSize.width == scroll.frame.width)
        #expect(canvas.frame.width == scroll.contentSize.width)
        #expect(divider.frame.minX == (canvas.bounds.width / 2).rounded())
    }

    @Test("The Merge editor's rows stay as wide as its clip view when unfolding brings the scroller")
    func mergeEditor() throws {
        let host = FlippedView()
        let window = Bench.window(with: host, size: NSSize(width: 1400, height: 900))
        defer { window.close() }
        // One change in 300 lines: folded, the rows fit; unfolded, they scroll.
        let base = (0..<300).map { "line \($0)" }
        var left = base
        left[150] = "left"
        let input = MergeEditorInput(
            path: "notes.txt",
            base: base.joined(separator: "\n"),
            left: left.joined(separator: "\n"),
            right: base.joined(separator: "\n"),
            leftSide: MergeEditorInput.Side(name: "main", role: "yours"),
            rightSide: MergeEditorInput.Side(name: "feature", role: "theirs")
        )
        let dialog = MergeEditor.show(input, in: window, onApply: { _ in }, onCancel: {})
        Bench.settle(window)
        let scroll = try innerScroll(in: dialog)
        let canvas = try #require(scroll.documentView)
        #expect(scroll.contentSize.width == scroll.frame.width)
        #expect(canvas.frame.width == scroll.contentSize.width)

        let unfold = try #require(
            descendants(of: dialog).compactMap { $0 as? ChromeButton }
                .first { $0.accessibilityLabel() == "Expand unchanged" }
        )
        #expect(unfold.accessibilityPerformPress())
        Bench.settle(window)
        #expect(scroll.contentSize.width < scroll.frame.width)
        #expect(canvas.frame.width == scroll.contentSize.width)
        // The result's column, its code view inside, and the column titles follow the narrower rows.
        let columns = MergeEditorColumns(width: scroll.contentSize.width, maxNumber: base.count)
        let code = try #require(descendants(of: canvas).compactMap { $0 as? CodeTextView }.first)
        let column = try #require(code.superview)
        #expect(column.frame.minX == columns.codeX(.result))
        #expect(column.frame.width == columns.codeWidth(.result))
        #expect(code.convert(code.bounds, to: canvas).minX == columns.codeX(.result))
        let result = try #require(
            descendants(of: dialog).compactMap { $0 as? TextLabel }.first { $0.stringValue == "Result" }
        )
        #expect(result.frame.minX == columns.codeX(.result) + MergeEditorMetrics.headerLeft)
    }

    @Test("Open file's rows stay as wide as the list when fewer matches hide its scroller")
    func quickOpen() async throws {
        let project = try BenchProject(name: "shop")
        defer { project.remove() }
        let files = filesStore(project)
        var listing = FilesStore.Listing()
        listing.files = (0..<40).map { "src/order\($0).php" } + ["README.md"]
        listing.isLoaded = true
        listing.isListed = true
        files.listings[files.copyPath] = listing
        let window = Bench.window(with: FlippedView(), size: NSSize(width: 1000, height: 800))
        defer { window.close() }
        let actions = NoFilesActions()
        let panel = QuickOpenPanel(store: files, actions: actions)
        panel.show(in: window)
        let scroll = try innerScroll(in: panel)
        let list = try #require(scroll.documentView)
        try await wait { list.frame.height > scroll.frame.height + 1 }
        Bench.settle(window)
        #expect(scroll.contentSize.width < scroll.frame.width)
        #expect(list.frame.width == scroll.contentSize.width)

        let field = try #require(descendants(of: panel).compactMap { $0 as? PlainField }.first)
        field.stringValue = "README"
        panel.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        try await wait { list.frame.height < FilesMetrics.panelRow * 3 }
        Bench.settle(window)
        #expect(scroll.contentSize.width == scroll.frame.width)
        #expect(list.frame.width == scroll.contentSize.width)
        panel.close()
        withExtendedLifetime(actions) {}
    }
}

/// Files actions that do nothing.
private final class NoFilesActions: FilesActions {
    func openQuickly(_ project: ProjectStore) {}
    func findInFiles(_ project: ProjectStore, folder: String?) {}
    func review(_ project: ProjectStore, _ copy: URL, file: String?) {}
    func focusEditor(_ project: ProjectStore) {}
    func rollback(_ project: ProjectStore, _ copy: URL, scope: ReviewScope) {}
}
