#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// The docs' pictures of Welcome, in the first launch before Connect a server: the first run with the folders found
/// in Claude Code, then the list with a group and a project's tabs unfolded.
///
/// The projects live in `~/Projects` of the run's own home, which Welcome shows as `~`; they leave the list before
/// Connect a server, so the first launch ends as it did and the second knows none of them.
extension SiteShotsScenario {
    /// A project of Welcome's pictures: its folder in `~/Projects`, the group it goes to, and the sessions Claude Code
    /// ran there, newest first, the newest `minutesAgo` before the run.
    struct WelcomeProject {
        let name: String
        let group: String?
        let prompts: [String]
        let minutesAgo: Int
    }

    /// The group of Welcome's picture.
    static let welcomeGroup = "Bookmarks"
    /// The project whose tabs are unfolded in the picture.
    static let unfoldedProject = "bookmarks"

    /// Five projects: the first three are where Claude Code ran before Drakkar, the rest have no sessions.
    static let welcomeProjects = [
        WelcomeProject(
            name: "bookmarks",
            group: welcomeGroup,
            prompts: [
                "Add tags to bookmarks, with a ?tag= filter on GET /bookmarks",
                "Why does POST /bookmarks answer 400 when the body is empty?",
                "Write the README section on running the tests",
                "Return 404 with a JSON body for unknown paths",
                "Sort GET /bookmarks newest first",
                "Add a created timestamp to each bookmark",
                "Test Store.remove with an id that is not there",
                "Explain how do_POST parses the body",
                "Move the port to a constant in app.py",
                "Add a curl example for DELETE to the README",
                "Make Store.all return a copy of the list",
                "Add type hints to bookmarks/store.py",
            ],
            minutesAgo: 25
        ),
        WelcomeProject(
            name: "bookmarks-extension",
            group: welcomeGroup,
            prompts: [
                "Add a toolbar button that saves the current tab to the API",
                "Read the API's address from the extension's options page",
                "Show a badge when the page is already bookmarked",
                "Write the manifest for Chrome and Firefox",
                "Handle the API being down with a short message",
            ],
            minutesAgo: 190
        ),
        WelcomeProject(
            name: "dotfiles",
            group: nil,
            prompts: [
                "Make my zsh prompt show the git branch",
                "Add an alias that runs the tests of the folder I am in",
            ],
            minutesAgo: 60 * 24 * 4
        ),
        WelcomeProject(name: "homepage", group: nil, prompts: [], minutesAgo: 0),
        WelcomeProject(name: "invoice-cli", group: nil, prompts: [], minutesAgo: 0),
    ]

    /// The folder of `project` in the run's own home: Welcome shows it as `~/Projects/<name>`.
    static func welcomeFolder(_ project: WelcomeProject, s: ScenarioContext) -> URL {
        s.root.home.appending(path: "Projects/\(project.name)", directoryHint: .isDirectory)
    }

    /// The pictures of Welcome of the first launch: `first-run`, then `welcome-list`; Welcome is empty again after.
    static func welcomeShots(s: ScenarioContext) async throws {
        let welcome = try await showFirstRun(s: s)
        try await showWelcomeList(from: welcome, s: s)
    }

    // MARK: - The first run

    /// Makes the projects' folders and Claude Code's sessions in three of them, then reopens Welcome from the Dock: its
    /// first run lists them under Found in Claude Code.
    private static func showFirstRun(s: ScenarioContext) async throws -> NSWindow {
        var first: NSWindow?
        try await s.step("Look at the Welcome window") {
        } expect: {
            first = try welcomeWindow(s: s)
        }
        let welcome = try s.found(first, "the Welcome window")
        try await s.prepare("The user's projects in ~/Projects; Claude Code ran in three of them before Drakkar") {
            for project in welcomeProjects {
                let folder = welcomeFolder(project, s: s)
                try await makeWelcomeRepository(project.name, at: folder, s: s)
                guard !project.prompts.isEmpty else { continue }
                try writeSessions(of: project, in: folder, s: s)
            }
        }
        try await s.step("Press ⇧⌘W (Close Window): Welcome closes") {
            try s.user.press("W", .command, in: welcome)
        } expect: {
            try s.check(!welcome.isVisible, "Welcome closed", got: "still open")
        }
        let found = welcomeProjects.filter { !$0.prompts.isEmpty }.map(\.name)
        var shown: NSWindow?
        try await s.step("Click Drakkar in the Dock: Welcome comes back", within: .seconds(30)) {
            _ = s.app.delegate.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
        } expect: {
            let window = try welcomeWindow(s: s)
            try s.check(s.ui.showsText("Found in Claude Code", in: window), "Found in Claude Code", got: "none")
            for name in found {
                try s.check(s.ui.showsText(name, in: window), "\(name) found", got: s.ui.buttonSummary(in: window))
            }
            shown = window
        }
        let window = try s.found(shown, "the Welcome window")
        try await waitForQuiet(window, s: s)
        await s.shot("first-run", of: window)
        return window
    }

    /// A git repository at `folder` with a first commit by the user.
    private static func makeWelcomeRepository(_ name: String, at folder: URL, s: ScenarioContext) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        _ = try await s.disk.git(["init", "-q", "-b", "main"], in: folder)
        _ = try await s.disk.git(["config", "user.name", "Sam Rivera"], in: folder)
        _ = try await s.disk.git(["config", "user.email", "sam@example.com"], in: folder)
        try await s.disk.commit("Start \(name)", writing: ["README.md": "# \(name)\n"], in: folder)
    }

    /// Writes the sessions of `project` as Claude Code keeps them, an hour apart from the newest, each file dated when
    /// its session ended.
    private static func writeSessions(of project: WelcomeProject, in folder: URL, s: ScenarioContext) throws {
        let real = URL(filePath: PathKey.realIfPresent(folder) ?? folder.path(percentEncoded: false))
        let sessions = project.prompts.enumerated().map { index, prompt in
            SessionsScenario.Session(
                id: UUID().uuidString.lowercased(),
                prompt: prompt,
                reply: "Done.",
                minutesAgo: project.minutesAgo + index * 60
            )
        }
        try SessionsScenario.write(sessions, of: real, home: s.root.home)
        let transcripts = s.root.home.appending(
            path: "claude/projects/\(ProjectFolderName.encode(real.path(percentEncoded: false)))",
            directoryHint: .isDirectory
        )
        for session in sessions {
            let ended = Date.now.addingTimeInterval(-60 * Double(session.minutesAgo - 1))
            try FileManager.default.setAttributes(
                [.modificationDate: ended],
                ofItemAtPath: transcripts.appending(path: "\(session.id).jsonl").path(percentEncoded: false)
            )
        }
    }

    /// The Welcome window on screen.
    private static func welcomeWindow(s: ScenarioContext) throws(ScenarioCheckFailure) -> NSWindow {
        try s.found(
            NSApp.windows.first { $0.isVisible && $0.windowController is WelcomeWindowController },
            "the Welcome window"
        )
    }

    // MARK: - The list

    /// Opens the five projects, bookmarks with a claude and a shell tab, closes them to Welcome, puts two in a group and
    /// unfolds bookmarks; after the picture they leave the list.
    private static func showWelcomeList(from welcome: NSWindow, s: ScenarioContext) async throws {
        for project in welcomeProjects {
            let folder = welcomeFolder(project, s: s)
            let window = try await s.openProject(folder)
            guard project.name == unfoldedProject else { continue }
            try await openTabs(in: try s.ui.project(at: folder), window: window, s: s)
        }
        try await closeProjectWindows(welcomeProjects.map { welcomeFolder($0, s: s) }, s: s)
        let list = try welcomeWindow(s: s)
        try await moveToNewGroup(welcomeProjects[0].name, in: list, s: s)
        try await moveToGroup(welcomeProjects[1].name, in: list, s: s)
        let folded = try WelcomeRecentScenario.row(of: unfoldedProject, in: list, s: s).frame.height
        try await s.step("Click the chevron of \(unfoldedProject)") {
            let row = try WelcomeRecentScenario.row(of: unfoldedProject, in: list, s: s)
            let chevron = try s.found(UIProbe.subtree(row).first { $0 is IconView }, "its chevron")
            try s.user.click(at: middle(of: chevron), in: list)
        } expect: {
            let row = try WelcomeRecentScenario.row(of: unfoldedProject, in: list, s: s)
            try s.check(row.frame.height > folded, "the tabs of \(unfoldedProject) unfolded", got: "folded")
        }
        try await waitForQuiet(list, s: s)
        await s.shot("welcome-list", of: list)
        try await s.prepare("The user removes the five projects from the list: the second launch knows none") {
            for project in welcomeProjects {
                s.app.store.knownProjects.removeKnownProject(welcomeFolder(project, s: s))
            }
        }
        try await waitForQuiet(list, s: s)
    }

    /// A claude tab that has started its session and a shell tab, as the user opens them.
    private static func openTabs(in project: ProjectStore, window: NSWindow, s: ScenarioContext) async throws {
        var claude: PaneModel?
        try await s.step("Choose File › New Claude Tab") {
            try s.user.choose("File", "New Claude Tab", in: window)
        } expect: {
            claude = try s.runningClaude(in: project)
        }
        let pane = try s.found(claude, "the claude pane")
        try await s.step("claude starts its session, as its hook tells") {
            try s.ui.terminal(of: pane).sendText("start", submit: true)
        } expect: {
            try s.check(pane.sessionID != nil, "its session", got: "none yet")
            try s.check(!pane.isStarting, "claude started", got: "starting")
        }
        try await s.step("Choose File › New Shell Tab", within: .seconds(30)) {
            try s.user.choose("File", "New Shell Tab", in: window)
        } expect: {
            try s.check(project.activeTab?.primaryKind == .shell, "a shell tab in front", got: "another tab")
        }
    }

    /// Closes the windows of the projects at `folders` with ⇧⌘W, as the user does, until Welcome shows.
    private static func closeProjectWindows(_ folders: [URL], s: ScenarioContext) async throws {
        let open = {
            folders.lazy.compactMap { try? s.ui.projectWindow(of: $0) }.first { $0.isVisible }
        }
        while let window = open() {
            try await s.step("Press ⇧⌘W (Close Window)") {
                try s.user.press("W", .command, in: window)
            } expect: {
                try s.check(!window.isVisible, "the project window closed", got: "still open")
            }
        }
        try await s.step("Look at Welcome") {
        } expect: {
            _ = try welcomeWindow(s: s)
        }
    }

    /// Project › Move to group › New group…, then ``welcomeGroup`` typed into the field.
    private static func moveToNewGroup(_ project: String, in welcome: NSWindow, s: ScenarioContext) async throws {
        try await WelcomeRecentScenario.openMoveMenu(of: project, in: welcome, s: s)
        var field: NSView?
        try await s.step("Click New group…") {
            try s.user.press(try s.ui.menuItem("New group…", in: welcome))
        } expect: {
            field = try s.found(
                s.ui.views(in: welcome).first { $0 is NewGroupView }.flatMap(WelcomeRecentScenario.nameField(in:)),
                "the name field of the new group"
            )
        }
        try await s.step("Type \(welcomeGroup) and press Return") {
            try s.user.focus(try s.found(field, "the name field of the new group"))
            s.user.type("\(welcomeGroup)\n", in: welcome)
        } expect: {
            let known = try s.found(
                s.app.store.knownProjects.knownProject(at: welcomeFolder(project, s: s)),
                "\(project) in the list"
            )
            try ScenarioCheckFailure.requireEqual(known.group, welcomeGroup, "the group of \(project)")
        }
    }

    /// Project › Move to group › ``welcomeGroup``.
    private static func moveToGroup(_ project: String, in welcome: NSWindow, s: ScenarioContext) async throws {
        try await WelcomeRecentScenario.openMoveMenu(of: project, in: welcome, s: s)
        try await s.step("Click \(welcomeGroup)") {
            try s.user.press(try s.ui.menuItem(welcomeGroup, in: welcome))
        } expect: {
            let known = try s.found(
                s.app.store.knownProjects.knownProject(at: welcomeFolder(project, s: s)),
                "\(project) in the list"
            )
            try ScenarioCheckFailure.requireEqual(known.group, welcomeGroup, "the group of \(project)")
        }
    }

    /// The folder of the welcome project named `name`.
    private static func welcomeFolder(_ name: String, s: ScenarioContext) -> URL {
        s.root.home.appending(path: "Projects/\(name)", directoryHint: .isDirectory)
    }
}
#endif
