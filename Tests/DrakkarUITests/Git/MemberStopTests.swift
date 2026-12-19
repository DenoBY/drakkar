import AppKit
import DrakkarCore
import DrakkarHost
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("A merge stopped in a project of a folder of several repositories")
struct MemberStopTests {
    @Test("The title bar and the Git log tell the stop with its project, and the log's Abort ends it there")
    func stopInAMember() async throws {
        let folder = try BenchProject(name: "shop")
        defer { folder.remove() }
        for name in ["api", "web"] {
            try await folder.run(["init", "-q", "-b", "main", name])
            try await folder.run(["-C", name, "commit", "-q", "--allow-empty", "-m", "initial"])
        }
        let web = folder.root.appending(path: "web")
        try Data("one\n".utf8).write(to: web.appending(path: "a.txt"))
        try await folder.run(["-C", "web", "add", "a.txt"])
        try await folder.run(["-C", "web", "commit", "-q", "-m", "add a"])
        try await folder.run(["-C", "web", "switch", "-q", "-c", "other"])
        try Data("two\n".utf8).write(to: web.appending(path: "a.txt"))
        try await folder.run(["-C", "web", "commit", "-q", "-am", "two"])
        try await folder.run(["-C", "web", "switch", "-q", "main"])
        try Data("three\n".utf8).write(to: web.appending(path: "a.txt"))
        try await folder.run(["-C", "web", "commit", "-q", "-am", "three"])
        _ = try? await folder.run(["-C", "web", "merge", "-q", "other"])
        let root = folder.store
        await root.refreshRepository()
        defer { root.members.forEach { $0.close() } }

        let stop = try #require(root.mainStop)
        #expect(stop.project == "web")
        #expect(root.gitState.inProgress == nil)

        let app = AppStore(
            services: folder.store.services,
            thisMac: .inProcess(),
            commandShortcut: Keymap.keys(ofNamed:in:)
        )
        root.app = app
        let model = WindowModel()
        model.projects = [root]
        app.windows = [model]
        let titleBar = TitleBarView(window: model, store: app, hooks: WindowHooks())
        let size = NSSize(width: 900, height: 600)
        let content = FlippedView(frame: NSRect(origin: .zero, size: size))
        let window = Bench.window(with: content, size: size)
        defer { window.close() }
        content.addSubview(titleBar)
        await Bench.drain()
        let branch = try #require(
            titleBar.subviews.first { $0.accessibilityIdentifier() == TitleBarView.branchIdentifier } as? ChromeButton
        )
        #expect(branch.toolTip?.contains("web: Merge of other") == true)

        let log = GitLogStore(
            project: root,
            services: GitScreenServices(details: folder.git, files: DiskFiles(runner: SystemProcessRunner()))
        )
        await log.abortOperation(stop.operation)

        #expect(root.mainStop == nil)
        #expect(root.notice == nil)
        let head = try String(contentsOf: web.appending(path: "a.txt"), encoding: .utf8)
        #expect(head == "three\n")
    }
}
