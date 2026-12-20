#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// A folder of a server opened as a project that lives only there, and its tab back after a relaunch.
///
/// After Connect a server, Welcome's Open folder asks for the machine; dev-1… opens the picker of its folders. Opened
/// while the server refuses the app's key, the picker says it can't reach it, with why; once the key is let in again,
/// Try again connects and the folders are listed. A path typed that the server lacks lists the nearest folder above
/// it, `~`, with a line saying so. A click lights `backend`, a git repository there, and Open opens it as a project of
/// its own: one tab whose store is the server's place, kept on Welcome with its server. The next launch opens its tab
/// again once the server answers.
enum ServerOpenFolderScenario {
    static let scenario = Scenario(
        block: .machines,
        covers: ScenarioPaths(
            "Sources/DrakkarState/Machines/ServerPlaces+ServerProjects.swift",
            "Sources/DrakkarMachineLink/RemoteFolders.swift",
            "Sources/DrakkarMachineLink/ServerAnswerWait.swift",
            "Sources/DrakkarState/MachineScreens/RemoteFolderModel.swift",
            "Sources/DrakkarUI/Machines/RemoteFolderView.swift",
            "Sources/DrakkarUI/Welcome/WelcomeListView.swift",
            "Sources/DrakkarMachineLink/PlaceSheets+AddTo.swift",
        ),
        summary:
            "A folder of a Docker server opened from Welcome's Open folder ▾ › dev-1…: the picker opened while the "
            + "server refuses the key says it can't reach it, Try again once it takes the key lists the server's "
            + "folders, a missing path typed lists ~ with a line saying so, Open opens backend as a project that "
            + "lives only there, its tab a store of the server's place, kept on Welcome with its server; the next launch opens the tab again once the server answers",
        launches: 3,
        needsServer: true
    ) { s in
        let server = try await s.prepare("Find the run's server") { try ScenarioServer.ofThisRun() }
        s.ui.exposeSwiftUIAccessibility()
        switch s.launch {
        case 1: try await ServerConnectScenario.connect(server, s: s)
        case 2: try await openFolder(on: server, s: s)
        default: try await tabAgain(on: server, s: s)
        }
    }

    /// The repository on the server the scenario opens.
    private static let folder = "backend"

    /// Whether the store read its repository on the server.
    private static func isRead(_ project: ProjectStore) -> Bool {
        if case .unknown = project.repository { return false }
        return true
    }

    private static func openFolder(on server: ScenarioServer, s: ScenarioContext) async throws {
        let store = s.app.store
        let home = try await s.prepare("A repository \(folder) in the server's home") {
            try await server.run(
                "mkdir -p ~/\(folder) && cd ~/\(folder) && git init -q && "
                    + "git -c user.name=t -c user.email=t@t commit -q --allow-empty -m one && echo $HOME"
            )
        }
        let root = URL(filePath: home, directoryHint: .isDirectory).appending(path: folder, directoryHint: .isDirectory)
        var shown: NSWindow?
        try await s.step("Wait for \(server.name) to answer", within: .seconds(60)) {
        } expect: {
            shown = try s.found(
                NSApp.windows.first { $0.isVisible && $0.windowController is WelcomeWindowController },
                "the Welcome window"
            )
            try s.check(store.machines.reached[server.name] != nil, "\(server.name) answers", got: "not yet")
        }
        let welcome = try s.found(shown, "the Welcome window")
        try await s.step("Click Open folder: it asks for the machine") {
            // Welcome without projects shows its first run, whose Open folder asks the same.
            let open = s.ui.views(in: welcome).first { view in
                view.accessibilityRole() == .button && view.accessibilityLabel()?.hasPrefix("Open folder") == true
            }
            try s.user.press(try s.found(open, "Open folder"))
        } expect: {
            _ = try s.ui.menuItem("This Mac…", in: welcome)
            _ = try s.ui.menuItem("\(server.name)…", in: welcome)
        }
        await s.shot("open-folder-menu", of: welcome)
        try await pickerOffline(on: server, in: welcome, s: s)
        await s.shot("picker", of: welcome)
        try await typeMissingPath(on: server, in: welcome, s: s)
        try await s.step("Click \(folder)") {
            try s.user.press(try s.ui.accessibleButton(folder, in: welcome))
        } expect: {
            let open = try s.found(s.ui.accessibleButtons("Open", in: welcome).last, "Open")
            try s.check(open.isEnabled, "Open on", got: "off")
        }
        try await s.step("Click Open: \(folder) opens as a project of \(server.name)", within: .seconds(30)) {
            let open = try s.found(s.ui.accessibleButtons("Open", in: welcome).last, "Open")
            try s.user.press(open)
        } expect: {
            let project = try s.found(store.appWindows.project(at: root), "\(folder) open")
            try s.check(project.isServerPlace, "its tab on \(server.name)", got: "on this Mac")
            try s.check(isRead(project), "read from \(server.name)", got: "not yet")
            let known = try s.found(store.knownProjects.knownProject(at: root), "\(folder) on Welcome")
            try s.check(known.livesOnServers, "it lives only on \(server.name)", got: "on this Mac")
        }
        let window = try s.ui.projectWindow(of: root)
        await s.shot("opened", of: window)
        try await s.quitForNextLaunch(from: window)
    }

    /// The picker opened while the server refuses the app's key: it can't reach it and says why, until Try again
    /// connects once the key is let in again and lists its folders.
    private static func pickerOffline(on server: ScenarioServer, in welcome: NSWindow, s: ScenarioContext)
        async throws
    {
        let store = s.app.store
        try await s.prepare("\(server.name) refuses the app's key and drops its connections") {
            try await server.goOffline()
        }
        try await s.step("Wait for \(server.name) to stop answering", within: .seconds(60)) {
        } expect: {
            try s.check(store.machines.reached[server.name] == nil, "\(server.name) not answering", got: "answers")
        }
        let unreachable = "Can't reach \(server.name)"
        try await s.step("Click \(server.name)…: it can't be reached", within: .seconds(60)) {
            try s.user.press(try s.ui.menuItem("\(server.name)…", in: welcome))
        } expect: {
            try s.check(s.ui.showsText(unreachable, in: welcome), "“\(unreachable)”", got: "no such line")
            _ = try s.ui.accessibleButton("Try again", in: welcome)
        }
        await s.shot("picker-unreachable", of: welcome)
        try await s.prepare("\(server.name) takes the app's key again") { try await server.comeBack() }
        try await s.step("Click Try again: \(server.name)'s folders", within: .seconds(60)) {
            try s.user.press(try s.ui.accessibleButton("Try again", in: welcome))
        } expect: {
            try s.check(!s.ui.showsText(unreachable, in: welcome), "no “\(unreachable)”", got: "still there")
            _ = try s.ui.accessibleButton(folder, in: welcome)
        }
    }

    /// A path typed that the server lacks: the picker lists the nearest folder above it that exists, `~`, and says
    /// why over its rows.
    private static func typeMissingPath(on server: ScenarioServer, in welcome: NSWindow, s: ScenarioContext)
        async throws
    {
        let missing = "~/projects/\(folder)"
        try await s.step("Click the path") {
            try s.user.focus(try pathField(showing: "~/", in: welcome, s: s))
        } expect: {
            let field = try pathField(showing: "~/", in: welcome, s: s)
            try s.check(field.currentEditor() != nil, "the path focused", got: s.ui.focus(in: welcome))
        }
        try await s.step("Type \(missing) and press ↵: \(server.name) lacks it, ~ is listed", within: .seconds(30)) {
            let field = try pathField(showing: "~/", in: welcome, s: s)
            let editor = try s.found(field.currentEditor() as? NSTextView, "the path's editor")
            editor.selectAll(nil)
            s.user.type(missing + "\n", in: welcome)
        } expect: {
            let note = "\(missing) doesn't exist on \(server.name)."
            try s.check(s.ui.showsText(note, in: welcome), "“\(note)”", got: "no such line")
            _ = try pathField(showing: "~/", in: welcome, s: s)
            _ = try s.ui.accessibleButton(folder, in: welcome)
        }
        await s.shot("picker-missing", of: welcome)
    }

    /// The picker's path field while it reads `text`.
    private static func pathField(showing text: String, in window: NSWindow, s: ScenarioContext)
        throws(ScenarioCheckFailure) -> NSTextField
    {
        let fields = s.ui.views(in: window).compactMap { $0 as? NSTextField }
        return try s.found(fields.first { $0.isEditable && $0.stringValue == text }, "the path showing “\(text)”")
    }

    private static func tabAgain(on server: ScenarioServer, s: ScenarioContext) async throws {
        let store = s.app.store
        try await s.step("Wait for \(folder)'s tab to come back from \(server.name)", within: .seconds(60)) {
        } expect: {
            let project = try s.found(
                store.appWindows.projects.first { $0.project.livesOnServers },
                "a project that lives only on \(server.name)"
            )
            try s.check(project.project.name == folder, folder, got: project.project.name)
            try s.check(isRead(project), "read from \(server.name)", got: "not yet")
        }
        let project = try s.found(store.appWindows.projects.first { $0.project.livesOnServers }, folder)
        await s.shot("tab-again", of: try s.ui.projectWindow(of: project.project.root))
    }
}
#endif
