import AppKit
import DrakkarCore
import DrakkarServices
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("Shown shortcuts follow Settings › Keymap")
struct KeymapShownKeysTests {
    @Test("A tooltip names the command's shortcut in brackets, and only the name without one")
    func tip() {
        #expect(Keymap.tip("New tab", command: "newTab", in: [:], fixed: []) == "New tab (⌘T)")
        #expect(Keymap.tip("New tab", command: "newTab", in: ["newTab": ""], fixed: []) == "New tab")
        #expect(Keymap.tip("Open a project", command: "openProject", in: [:], fixed: []) == "Open a project")
    }

    @Test("After Commit gets another shortcut, the Git log's Commit… link and the branch menu's Commit… show it")
    func commitFollowsKeymap() async throws {
        let bench = try BenchProject(name: "keymap")
        defer { bench.remove() }
        try bench.run(["init", "-q", "-b", "main"])
        let project = bench.store
        let app = AppStore(services: project.services)
        project.app = app
        let panel = GitLogPanel(
            store: GitLogStore(project: project, services: Self.gitServices(bench)),
            diff: CommitDiffStore(project: project),
            project: project,
            feature: GitFeature(services: Self.gitServices(bench))
        )
        let link = try #require(Self.button("Commit…", in: panel))
        #expect(link.toolTip == "Commit… (⌘K)")
        #expect(Self.commitKey(of: project) == "⌘K")

        let commit = try #require(Keymap.commands.first { $0.id == "commit" })
        var settings = app.settings
        settings.keymap = Keymap.assigning(Shortcut("⌥⌘J"), to: commit, in: settings.keymap)
        await app.saveSettings(settings)

        #expect(await Self.eventually { link.toolTip == "Commit… (⌥⌘J)" })
        #expect(Self.commitKey(of: project) == "⌥⌘J")
    }

    private static func gitServices(_ bench: BenchProject) -> GitScreenServices {
        GitScreenServices(details: bench.git, files: SystemFileReader())
    }

    /// The key Commit… shows in the branch menu of `project`.
    private static func commitKey(of project: ProjectStore) -> String? {
        let items = BranchMenu.entries(for: project, refs: [], hooks: WindowHooks()).compactMap { entry in
            guard case .item(let item) = entry else { return nil as MenuItem? }
            return item
        }
        return items.first { $0.title == "Commit…" }?.key
    }

    private static func button(_ title: String, in view: NSView) -> ChromeButton? {
        if let button = view as? ChromeButton, button.title == title { return button }
        return view.subviews.lazy.compactMap { button(title, in: $0) }.first
    }

    /// Waits until `condition` holds: an observation loop renders again on a later turn.
    private static func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<500 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }
}
