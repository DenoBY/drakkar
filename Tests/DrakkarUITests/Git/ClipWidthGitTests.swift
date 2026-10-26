import AppKit
import DrakkarCore
import DrakkarServices
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("Git lists beside their scroller")
struct ClipWidthGitTests {
    /// Every view under `view`, depth first.
    private func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    @Test("Commit's file rows end before the scroller, not under it")
    func commitFiles() async throws {
        let project = try BenchProject(name: "shop")
        defer { project.remove() }
        try project.fill(commits: 1, local: 0, remote: 0, tags: 0)
        let folder = project.root.appending(path: "src", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for index in 0..<40 {
            try Data("<?php\n".utf8).write(to: folder.appending(path: "Order\(index).php"))
        }
        try project.run(["add", "src"])
        let store = CommitStore(
            project: project.store,
            services: GitScreenServices(details: project.git, files: SystemFileReader()),
            allFiles: false,
            message: nil
        )
        await store.load()
        let (dialog, _) = CommitDialog.make(store: store, onResolve: { _ in }, onDone: { _, _ in })
        let window = Bench.window(with: dialog, size: NSSize(width: 920, height: 700))
        defer { window.close() }
        Bench.settle(window)
        let scroll = try #require(
            descendants(of: dialog).compactMap { $0 as? NSScrollView }.first { $0.documentView is CheckTree }
        )
        let list = try #require(scroll.documentView)
        #expect(scroll.contentSize.width < scroll.frame.width)
        #expect(list.frame.width == scroll.contentSize.width)
    }

    @Test("New branch's From rows end before the scroller, not under it")
    func newBranchBases() async throws {
        let project = try BenchProject(name: "shop")
        defer { project.remove() }
        try project.fill(commits: 3, local: 12, remote: 1, tags: 1)
        let store = NewBranchStore(project: project.store)
        await store.load()
        let (dialog, _) = NewBranchDialog.make(store: store, onCreate: {}, onCancel: {})
        let window = Bench.window(with: dialog, size: NSSize(width: 460, height: 500))
        defer { window.close() }
        Bench.settle(window)
        let picker = try #require(descendants(of: dialog).compactMap { $0 as? ClickableSurface }.first)
        #expect(picker.accessibilityPerformPress())
        Bench.settle(window)
        let scroll = try #require(
            descendants(of: dialog).compactMap { $0 as? NSScrollView }.first { scroll in
                scroll.documentView?.subviews.contains { $0 is ClickableSurface } == true
            }
        )
        let list = try #require(scroll.documentView)
        #expect(scroll.contentSize.width < scroll.frame.width)
        #expect(list.frame.width == scroll.contentSize.width)
        #expect(list.subviews.allSatisfy { $0.frame.maxX <= scroll.contentSize.width })
    }
}
