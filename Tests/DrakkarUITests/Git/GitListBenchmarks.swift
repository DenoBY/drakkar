import AppKit
import DrakkarCore
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState
@testable import DrakkarUI

/// Times one key in the lists of the Git windows, from the key to the drawn frame.
///
/// Run with `DRAKKAR_BENCH=1 swift test --filter GitListBenchmarks`.
@MainActor
@Suite("Git list benchmarks", .enabled(if: Bench.isOn))
struct GitListBenchmarks {
    /// Typing `feature/order-1` and back: the first letters match every branch and commit.
    private static let typed = [
        "f", "fe", "fea", "feat", "featu", "featur", "feature", "feature/", "feature/o", "feature/or",
        "feature/order", "feature/order-1", "feature/order", "feature/o", "feature", "fe",
    ]

    @Test("Checkout tag or revision: 500 branches, 20 tags, 1000 commits")
    func checkout() async throws {
        let project = try BenchProject(name: "shop")
        defer { project.remove() }
        try project.fill(commits: 1000, local: 300, remote: 200, tags: 20)
        let store = CheckoutStore(project: project.store, details: project.git)
        await store.load()
        try #require(store.error == nil)
        #expect(store.matchCount >= 500)
        let (dialog, focus) = CheckoutDialog.make(store: store, onCheckout: {}, onCancel: {})
        let window = Bench.window(with: dialog, size: NSSize(width: 600, height: 640))
        Bench.settle(window)
        let field = try #require(focus as? NSTextField)
        let delegate = try #require(field.delegate)
        await Bench.measure("Checkout keystroke, 500 branches + 1000 commits", steps: Self.typed.count * 2) { index in
            field.stringValue = Self.typed[index % Self.typed.count]
            delegate.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
            await Bench.drain()
            Bench.settle(window)
        }
        #expect(store.query == Self.typed[(Self.typed.count * 2 - 1) % Self.typed.count])
        field.stringValue = "feature"
        delegate.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
        await Bench.drain()
        Bench.settle(window)
        let rows = store.matchCount
        await Bench.measure("Checkout ↓ with \(rows) matches", steps: 30) { _ in
            _ = delegate.control?(field, textView: NSTextView(), doCommandBy: #selector(NSResponder.moveDown(_:)))
            await Bench.drain()
            Bench.settle(window)
        }
        withExtendedLifetime(window) {}
    }

    @Test("New branch: typing a name with 500 branches to start from")
    func newBranch() async throws {
        let project = try BenchProject(name: "shop")
        defer { project.remove() }
        try project.fill(commits: 50, local: 300, remote: 200, tags: 20)
        let store = NewBranchStore(project: project.store)
        await store.load()
        #expect(store.bases.count >= 500)
        let (dialog, focus) = NewBranchDialog.make(store: store, onCreate: {}, onCancel: {})
        let window = Bench.window(with: dialog, size: NSSize(width: 460, height: 400))
        Bench.settle(window)
        let field = try #require(focus as? NSTextField)
        let delegate = try #require(field.delegate)
        let name = "fix/order-total-rounding"
        await Bench.measure("New branch keystroke, 520 bases", steps: name.count) { index in
            field.stringValue = String(name.prefix(index + 1))
            delegate.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
            await Bench.drain()
            Bench.settle(window)
        }
        #expect(store.name == name)
        withExtendedLifetime(window) {}
    }

    @Test("Git log Branch filter: 500 branches and 20 tags per keystroke")
    func logBranchFilter() {
        let refs: [(name: String, kind: Ref.Kind)] =
            (0..<300).map { ("feature/order-\($0)-coupon", .local) }
            + (0..<200).map { ("origin/feature/cart-\($0)-total", .remote) }
            + (0..<20).map { ("v1.\($0).0", .tag) }
        var query = ""
        // The content GitLogPanel.branchContent makes for the query.
        let popover = FilterPopover(width: FilterPopover.width(paths: false), label: "Branch") { _ in
            var rows: [PopoverRow] = [
                .option(title: "All branches", icon: .list, iconColor: Theme.Color.textMuted, note: nil, isOn: true) {},
                .divider,
            ]
            for (title, kind) in [("LOCAL", Ref.Kind.local), ("REMOTE", .remote), ("TAGS", .tag)] {
                let matching = refs.filter {
                    $0.kind == kind && (query.isEmpty || $0.name.localizedCaseInsensitiveContains(query))
                }
                guard !matching.isEmpty else { continue }
                rows.append(.label(title))
                for ref in matching {
                    rows.append(
                        .option(
                            title: ref.name,
                            icon: kind == .tag ? .tag : .branch,
                            iconColor: Theme.Color.statusRemote,
                            note: nil,
                            isOn: false
                        ) {}
                    )
                }
            }
            return PopoverContent(search: "Search branches", rows: rows)
        }
        let host = FlippedView()
        let window = Bench.window(with: host, size: NSSize(width: 800, height: 600))
        host.addSubview(popover)
        popover.frame = NSRect(x: 20, y: 20, width: FilterPopover.width(paths: false), height: 420)
        popover.rebuild()
        Bench.settle(window)
        Bench.measure("Git log Branch filter keystroke, 520 refs", steps: Self.typed.count * 2) { index in
            query = Self.typed[index % Self.typed.count]
            popover.rebuild()
            Bench.settle(window)
        }
        withExtendedLifetime(window) {}
    }

    @Test("CHANGED FILES with 1000 files: ↓ moves the selection")
    func changedFiles() throws {
        let paths = Self.changedPaths(1000)
        let files = paths.enumerated().map { index, path in
            ReviewFile(
                path: path,
                kind: index % 9 == 0 ? .untracked : (index % 7 == 0 ? .added : .modified),
                additions: index % 40,
                deletions: index % 13
            )
        }
        let tree = ChangedFilesTree()
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.documentView = tree
        let window = Bench.window(with: scroll, size: NSSize(width: 300, height: 900))
        tree.frame = NSRect(x: 0, y: 0, width: 300, height: 0)
        // Review shows the file the tree selected and hands the selection back, as the store does.
        tree.onSelect = { path in tree.show(files, selected: path, unversionedOpen: true) }
        tree.show(files, selected: files[1].path, unversionedOpen: true)
        Bench.settle(window)
        Bench.measure("CHANGED FILES rows built for another selection, 1000 files", steps: 10) { index in
            tree.show(files, selected: files[index + 2].path, unversionedOpen: true)
        }
        let clock = ContinuousClock()
        var drawing = Duration.zero
        for index in 0..<10 {
            tree.show(files, selected: files[index + 20].path, unversionedOpen: true)
            drawing += clock.measure { Bench.settle(window) }
        }
        print("BENCH CHANGED FILES layout and drawing after a rebuild, 1000 files: mean \(drawing / 10)")
        _ = window.makeFirstResponder(tree)
        let down = try Bench.key(125, "\u{F701}")
        Bench.measure("CHANGED FILES ↓, 1000 files", steps: 10) { _ in
            tree.keyDown(with: down)
            Bench.settle(window)
        }
        withExtendedLifetime(window) {}
    }

    @Test("Compare with disk: F7 to the next of 150 differences in 3000 lines")
    func mergeView() async throws {
        let project = try BenchProject(name: "shop")
        defer { project.remove() }
        let files = FilesStore(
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
        let base = (1...3000).map { "        $this->value\($0) = $request->input('field_\($0)', null);" }
        var mine = base
        var disk = base
        for line in stride(from: 10, to: 3000, by: 20) {
            // Every other difference is yours, the rest the agent's.
            if line % 40 == 10 {
                mine[line] = "        $mine = \(line);"
            } else {
                disk[line] = "        $disk = \(line);"
            }
        }
        let document = EditorDocument(copy: project.root, path: "app/Big.php")
        document.merge = FilesStore.mergeSession(
            base: base.joined(separator: "\n"),
            mine: mine.joined(separator: "\n"),
            disk: disk.joined(separator: "\n"),
            agent: "claude"
        )
        let count = document.merge?.choices.count ?? 0
        #expect(count >= 100)
        let view = MergeView(.agent, document: document, store: files)
        let window = Bench.window(with: view, size: NSSize(width: 1200, height: 900))
        Bench.settle(window)
        let f7 = try Bench.key(98, "\u{F70A}")
        await Bench.measure("Merge F7, \(count) differences in 3000 lines", steps: 30) { _ in
            view.keyDown(with: f7)
            await Bench.drain()
            Bench.settle(window)
        }
        #expect(document.merge?.current != 0)
        withExtendedLifetime(window) {}
    }

    private static func changedPaths(_ count: Int) -> [String] {
        let folders = [
            "app/Http/Controllers/Api/V1", "app/Http/Controllers/Admin", "app/Models", "app/Services/Billing",
            "app/Services/Orders", "app/Jobs", "database/migrations", "resources/views/admin/orders",
            "routes", "tests/Feature/Api", "tests/Unit/Services", "config", "public/js/components",
        ]
        return (0..<count).map { "\(folders[$0 % folders.count])/SomeLongClassName\($0).php" }
    }
}
