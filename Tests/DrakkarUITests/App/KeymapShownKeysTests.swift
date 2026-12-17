import AppKit
import DrakkarHost
import DrakkarServices
import DrakkarTestSupport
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

    @Test("Every command a text of the State names is a Keymap command, and its text follows the keymap")
    func namedCommands() throws {
        let ids = Set(Keymap.commands.map(\.id))
        #expect(NamedCommand.allCases.allSatisfy { ids.contains($0.rawValue) })
        let push = try #require(Keymap.commands.first { $0.id == "push" })
        let keymap = Keymap.assigning(Shortcut("⌥⌘P"), to: push, in: [:])
        #expect(
            UpstreamText.branchHint(.unset, ahead: 0, behind: 0, branch: "x", keys: Keymap.commandKeys(in: keymap))
                == "Not on origin yet: Push… (⌥⌘P) puts it there"
        )
    }

    @Test("After Commit gets another shortcut, the Git log's Commit… link and the branch menu's Commit… show it")
    func commitFollowsKeymap() async throws {
        let bench = try BenchProject(name: "keymap")
        defer { bench.remove() }
        try await bench.run(["init", "-q", "-b", "main"])
        let project = bench.store
        let app = AppStore(services: project.services, thisMac: .inProcess(), commandShortcut: Keymap.keys(ofNamed:in:))
        project.app = app
        let panel = GitLogPanel(
            store: GitLogStore(project: project, services: Self.gitServices(bench)),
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

        #expect(await eventually { link.toolTip == "Commit… (⌥⌘J)" })
        #expect(Self.commitKey(of: project) == "⌥⌘J")
    }

    private static func gitServices(_ bench: BenchProject) -> GitScreenServices {
        GitScreenServices(details: bench.git, files: DiskFiles(runner: SystemProcessRunner()))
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
}
