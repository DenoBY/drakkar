import AppKit
import DrakkarCore
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("New branch From list")
struct NewBranchFromListTests {
    /// Every view under `view`, depth first.
    private func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    /// The From button and the rows of the From list that are on screen.
    private func parts(of dialog: NSView) -> (picker: ClickableSurface, rows: [ClickableSurface]) {
        let surfaces = descendants(of: dialog).compactMap { $0 as? ClickableSurface }
        let rows = surfaces.dropFirst().filter { !$0.isHiddenOrHasHiddenAncestor }
        return (surfaces[0], Array(rows))
    }

    /// The name and note of a row, as it shows them.
    private func texts(of row: NSView) -> [String] {
        row.subviews.compactMap { ($0 as? TextLabel)?.stringValue }
    }

    private func type(_ text: String, into field: NSTextField) async throws {
        let delegate = try #require(field.delegate)
        field.stringValue = text
        delegate.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
        for _ in 0..<4 { await Task.yield() }
    }

    @Test("The open list shows every base with the chosen one lit, while a name is typed and after a pick")
    func rows() async throws {
        let project = try BenchProject(name: "shop")
        defer { project.remove() }
        try await project.fill(commits: 3, local: 2, remote: 1, tags: 1)
        let store = NewBranchStore(project: project.store)
        await store.load()
        let names = store.bases.map(\.name)
        // Without a refresh the project knows no current branch: HEAD stands for it.
        #expect(
            names == [
                "HEAD", "feature/order-0-coupon", "feature/order-1-coupon", "main", "origin/feature/cart-0-total",
                "v1.0.0",
            ]
        )
        let (dialog, focus) = NewBranchDialog.make(store: store, onCreate: {}, onCancel: {})
        let window = Bench.window(with: dialog, size: NSSize(width: 460, height: 500))
        defer { window.close() }
        Bench.settle(window)
        let field = try #require(focus as? NSTextField)
        #expect(parts(of: dialog).rows.isEmpty)

        try await type("fix/total", into: field)
        #expect(parts(of: dialog).rows.isEmpty)
        #expect(parts(of: dialog).picker.accessibilityPerformPress())
        Bench.settle(window)
        var rows = parts(of: dialog).rows
        #expect(
            rows.map { texts(of: $0) } == [
                ["HEAD", "current"], ["feature/order-0-coupon", "local"], ["feature/order-1-coupon", "local"],
                ["main", "local"], ["origin/feature/cart-0-total", "remote"], ["v1.0.0", "tag"],
            ]
        )
        #expect(rows.map { $0.background != nil } == [true, false, false, false, false, false])

        try await type("fix/total-rounding", into: field)
        Bench.settle(window)
        #expect(parts(of: dialog).rows.map { texts(of: $0)[0] } == names)

        #expect(rows[4].accessibilityPerformPress())
        for _ in 0..<4 { await Task.yield() }
        Bench.settle(window)
        #expect(store.base?.name == "origin/feature/cart-0-total")
        #expect(parts(of: dialog).rows.isEmpty)
        #expect(parts(of: dialog).picker.accessibilityPerformPress())
        Bench.settle(window)
        rows = parts(of: dialog).rows
        #expect(rows.map { texts(of: $0)[0] } == names)
        #expect(rows.map { $0.background != nil } == [false, false, false, false, true, false])
        #expect(store.name == "fix/total-rounding")
    }
}
