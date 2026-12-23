#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// The place of a project on a server that stops answering, then answers again.
///
/// With a workspace's uncommitted change there open in Review and its tree read in Files, the server refuses the
/// app's key and drops its connections: Review shows the strip with Reconnect, the branch menu says the machine is
/// offline, a click on the greyed Merge says why, a note written then is kept on this Mac, Files is read-only and a
/// file not open says Can't open. Once the server
/// lets the key in again, Reconnect of the strip connects: the note is on the server and the file opens.
enum ServerOfflineScenario {
    static let file = "app.py"
    static let other = "notes.md"
    static let committed = "alpha\nbeta\ngamma\n"
    static let changed = "gamma(1)"
    static let text = "Written offline"

    static let scenario = Scenario(
        block: .machines,
        covers: ScenarioPaths(
            "Sources/DrakkarState/Review/Notes/ReviewNotebook+Offline.swift",
            "Sources/DrakkarState/Project/Places/TabPlaces+MachineCache.swift",
            "Sources/DrakkarServices/Persistence/MachineCacheStore.swift",
            "Sources/DrakkarUI/Machines/OfflineStrip.swift",
            "Sources/DrakkarUI/Machines/MachineBannerView.swift",
            "Sources/DrakkarUI/Components/SpinnerView.swift",
            "Sources/DrakkarUI/Files/FilesWorkArea.swift",
            "Sources/DrakkarUI/Files/FilesStatusBar.swift",
            "Sources/DrakkarUI/Files/FilesStatusFit.swift",
            "Sources/DrakkarState/Notices/MachineNotice.swift",
        ),
        summary:
            "A project's place on a Docker server that stops answering: Review shows the offline strip and keeps a note "
            + "written then on this Mac, the branch menu says the server is offline, Files is read-only and a file not "
            + "open says Can't open, and a notice says Lost connection to it; Reconnect once the server answers again "
            + "puts the note there, opens the file and tells it is back online; "
            + "a launch while it does not answer shows the place's saved tab waiting for it, and Remove machine with "
            + "Stop drakkar-host keeps it with why after 20 s until Remove without stopping",
        launches: 3,
        needsServer: true,
        // The second launch's own steps take about a minute on an idle Mac, half of it waits on the server.
        timeLimit: .seconds(240)
    ) { s in
        let server = try await s.prepare("Find the run's server") { try ScenarioServer.ofThisRun() }
        s.ui.exposeSwiftUIAccessibility()
        switch s.launch {
        case 1: try await ServerConnectScenario.connect(server, s: s)
        case 2: try await goOffline(server, s: s)
        default: try await offlineFromTheStart(server, s: s)
        }
    }

    // MARK: - Third launch

    /// The server does not answer from the start: the place's tab of the last launch shows from its saved layout, its
    /// pane waiting for the server; Remove machine with Stop drakkar-host waits 20 s, keeps the server and says why,
    /// and Remove without stopping removes it.
    private static func offlineFromTheStart(_ server: ScenarioServer, s: ScenarioContext) async throws {
        let store = s.app.store
        var shown: ProjectStore?
        try await s.step("Look at the tab strip", within: .seconds(30)) {
        } expect: {
            let project = try s.found(store.appWindows.projects.first, "sundial open again")
            let place = try s.found(project.places.stores.first, "the place on \(server.name) from the cache")
            try s.check(store.machines.reached[server.name] == nil, "\(server.name) not answering", got: "answering")
            let pane = try s.found(place.tabs.first?.orderedPanes.first, "the place's tab of the last launch")
            try s.check(pane.command == nil, "its pane waiting for \(server.name)", got: "started")
            try s.check(project.strip.tabs.contains { $0.tab === place.tabs.first }, "in the strip", got: "not there")
            // Its strip says why its attempt failed: a saved server asks nothing, and its key is refused.
            let marks = try s.found(s.app.delegate.hooks.machines, "the machines' labels")
            let retry = marks.machines.servers.first { $0.name == server.name }?.retry
            try s.check(
                retry?.reason == "Sign-in needed" && retry?.triedAt != nil,
                "why \(server.name) does not answer and when it was tried",
                got: retry.map { "\($0.reason ?? "no reason"), tried \($0.triedAt ?? "never")" } ?? "nothing"
            )
            shown = project
        }
        let project = try s.found(shown, "sundial")
        let window = try s.ui.projectWindow(of: project.project.root)
        await s.shot("offline-tabs", of: window)
        var opened: NSWindow?
        try await s.step("Press ⌘, (Settings…)") {
            try s.user.press(",", .command, in: window)
        } expect: {
            let found = try s.found(
                NSApp.windows.first { $0.isVisible && $0.windowController is SettingsWindowController },
                "the Settings window"
            )
            // Its pages are SwiftUI's, laid out after the window shows.
            _ = try s.ui.accessibleButton("Machines", in: found)
            opened = found
        }
        let settings = try s.found(opened, "the Settings window")
        try await s.step("Click Machines", within: .seconds(30)) {
            try s.user.press(try s.ui.accessibleButton("Machines", in: settings))
        } expect: {
            _ = try ServerPlaceScenario.machineRowMenu(server.name, in: settings, s: s)
        }
        try await s.step("Right-click \(server.name) in the list") {
            try s.user.showMenu(of: try ServerPlaceScenario.machineRowMenu(server.name, in: settings, s: s))
        } expect: {
            _ = try s.ui.accessibleButton("Remove machine…", in: settings)
        }
        try await s.step("Choose Remove machine…") {
            try s.user.press(try s.ui.accessibleButton("Remove machine…", in: settings))
        } expect: {
            try s.check(s.ui.showsText("Remove \(server.name)?", in: settings), "the Remove sheet", got: "not up")
        }
        try await s.step("Tick Stop Drakkar on the server") {
            try s.user.press(try ServerPlaceScenario.box(ServerPlaceScenario.stopTitle, in: settings, s: s))
        } expect: {
            let box = try ServerPlaceScenario.box(ServerPlaceScenario.stopTitle, in: settings, s: s)
            try ScenarioCheckFailure.requireEqual(box.value, "on", "Stop Drakkar on the server")
        }
        let failed = "Couldn't stop Drakkar on the server: it stayed offline for 20 s."
        try await s.step("Click Remove", within: .seconds(45)) {
            try s.user.press(try s.ui.accessibleButton("Remove", in: settings))
        } expect: {
            try s.check(s.ui.showsText(failed, in: settings), "why it did not stop", got: "not there")
            let saved = try SavedMachines.read(in: s.root).servers.map(\.name)
            try ScenarioCheckFailure.requireEqual(saved, [server.name], "\(server.name) kept in the list")
            _ = try s.ui.accessibleButton("Retry", in: settings)
            _ = try s.ui.accessibleButton("Remove without stopping", in: settings)
        }
        await s.shot("stop-failed", of: settings)
        try await s.step("Click Remove without stopping", within: .seconds(30)) {
            try s.user.press(try s.ui.accessibleButton("Remove without stopping", in: settings))
        } expect: {
            let saved = try SavedMachines.read(in: s.root).servers
            try s.check(saved.isEmpty, "\(server.name) gone from the machine list", got: "\(saved.map(\.name))")
            try s.check(!s.ui.showsText("Remove \(server.name)?", in: settings), "the sheet closed", got: "still up")
        }
    }

    private static func goOffline(_ server: ScenarioServer, s: ScenarioContext) async throws {
        let store = s.app.store
        let repo = try await s.prepare("sundial on this Mac with \(file) and \(other)") {
            let repo = try await s.disk.makeGitRepository("sundial")
            try await s.disk.commit("Add files", writing: [file: committed, other: "# Notes\n"], in: repo)
            return repo
        }
        let folder = try await s.prepare("The same sundial on \(server.name)") {
            let bundle = repo.deletingLastPathComponent().appending(path: "sundial.bundle")
            try await s.disk.git(["bundle", "create", "-q", bundle.path(percentEncoded: false), "--all"], in: repo)
            let bytes = try Data(contentsOf: bundle).base64EncodedString()
            return try await server.run(
                "mkdir -p projects && echo '\(bytes)' | base64 -d > sundial.bundle"
                    + " && git clone -q -b main sundial.bundle projects/sundial && cd projects/sundial && pwd"
            )
        }
        let window = try await s.openProject(repo)
        var hostId: HostID?
        try await s.step("Wait for \(server.name) to answer", within: .seconds(60)) {
        } expect: {
            hostId = try s.found(store.machines.reached[server.name], "\(server.name) answering").hostId
        }
        try await s.prepare("sundial has a place on \(server.name), as Add to leaves it") {
            let id = try s.found(hostId, "the host id of \(server.name)")
            store.knownProjects.addPlace(
                ProjectPlace(hostId: id, path: URL(filePath: folder, directoryHint: .isDirectory)),
                toProjectAt: repo
            )
        }
        let project = try s.ui.project(at: repo)
        var placeRow: WorkspaceRowView?
        try await s.step("Look at the sidebar", within: .seconds(30)) {
        } expect: {
            let place = try s.found(project.places.stores.first, "the store of the place on \(server.name)")
            try s.check(place.workspaceLayout != nil, "its repository read", got: "not yet")
            placeRow = try ServerPlaceScenario.mainRow(on: server.name, in: window)
        }
        // A row of another place without tabs shows its menu over this Mac's place; New shell tab shows the place.
        try await s.step("Click main on \(server.name)") {
            let row = try s.found(placeRow, "the row of main on \(server.name)")
            try s.user.click(at: row.convert(NSPoint(x: row.bounds.midX, y: row.bounds.midY), to: nil), in: window)
        } expect: {
            _ = try s.ui.menuItem("New shell tab", in: window)
        }
        try await s.step("Click New shell tab", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("New shell tab", in: window))
        } expect: {
            let place = try s.found(project.places.stores.first, "the store of the place")
            try s.check(project.shownStore === place, "the tab shows the place on \(server.name)", got: "this Mac's")
            let pane = try s.found(place.tabs.first?.orderedPanes.first, "a pane in the place's tab")
            try s.check(pane.serverSession != nil, "a session on \(server.name)", got: "none yet")
        }
        let place = try s.found(project.places.stores.first, "the store of the place on \(server.name)")
        try await s.prepare("A workspace of sundial on \(server.name) with a shell tab") {
            await place.creations.newWorkspace(NewWorkspaceRequest(branchName: "notes", agent: .shell))
        }
        // The place's first workspace asks about its setup first.
        let question = "Set up workspaces for sundial?"
        try await s.step("Look at the question", within: .seconds(30)) {
        } expect: {
            _ = try s.ui.requireDialog(question, in: window)
        }
        var made: WorkspaceModel?
        try await s.step("Click Nothing to set up", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog(question, in: window)
            try s.user.press(try s.ui.button("Nothing to set up", in: window, inside: dialog))
        } expect: {
            let workspace = try s.found(place.workspaces.first, "the new workspace on \(server.name)")
            try s.check(!place.isPreparing(workspace), "it set up", got: "still preparing")
            try s.check(place.tabs.contains { $0.workspacePath == workspace.path }, "its shell tab", got: "none yet")
            made = workspace
        }
        let workspace = try s.found(made, "the new workspace")
        try await s.prepare("\(file) changed in \(workspace.name) on \(server.name)") {
            let path = workspace.path.path(percentEncoded: false)
            _ = try await server.run("printf 'alpha\\nbeta\\n\(changed)\\n' > '\(path)/\(file)'")
        }
        try await s.step("Press ⇧⌘E (Files)", within: .seconds(30)) {
            try s.user.press("e", [.command, .shift], in: window)
        } expect: {
            _ = try s.ui.treeRow(startingWith: other, in: window)
        }
        try await s.step("Click \(file) in the tree", within: .seconds(30)) {
            try s.user.press(try s.ui.treeRow(startingWith: file, in: window))
        } expect: {
            let editor = try s.ui.editorText(in: window)
            try s.check(editor.string.contains(changed), "\(file) in the editor", got: editor.string)
            try s.check(editor.isEditable, "the editor taking edits", got: "read-only")
            // A server's file tab names its copy and machine, as the edit is saved there.
            let label = "\(workspace.name) · \(server.name) · "
            let tips = s.ui.views(in: window).compactMap(\.toolTip).filter { $0.hasSuffix(file) }
            try s.check(
                tips.contains { $0.hasPrefix(label) },
                "the tab saying \(label)…",
                got: tips.joined(separator: " | ")
            )
        }
        try await s.step("Press ⌘4 (Review)", within: .seconds(30)) {
            try s.user.choose("View", "Review", in: window)
        } expect: {
            _ = try s.ui.changedFileRow(file, in: window)
        }
        try await s.step("Click \(file) in CHANGED FILES") {
            try s.user.press(try s.ui.changedFileRow(file, in: window))
        } expect: {
            let diff = try s.ui.diffView(in: window)
            try s.check(diff.rows.contains { $0.line?.text == changed }, "\(changed) in the diff", got: "not yet")
        }

        try await s.prepare("\(server.name) stops answering: its connections drop, the app's key is refused") {
            try await server.goOffline()
        }
        try await s.step("Wait for \(server.name) to go offline", within: .seconds(60)) {
        } expect: {
            try s.check(store.machines.reached[server.name] == nil, "\(server.name) not answering", got: "answering")
            let strip = try s.found(strip(in: window), "the offline strip in the Changes panel")
            try s.check(
                strip.sentence.hasPrefix("No connection to \(server.name) since"),
                "the strip naming \(server.name)",
                got: strip.sentence
            )
            // Why, in plain words, as its last attempt told: the server took the key no more, and only Reconnect may ask.
            try s.check(
                strip.sentence.contains(". Sign-in needed. "),
                "the strip saying why: Sign-in needed",
                got: strip.sentence
            )
            let diff = try s.ui.diffView(in: window)
            try s.check(diff.rows.contains { $0.line?.text == changed }, "the last known diff", got: "gone")
            // No ↶ on a block, and Rollback this change greyed with why.
            try s.check(
                diff.rollbackRefusal?.hasPrefix("\(server.name) is offline since") == true,
                "the blocks' rollback off, saying \(server.name) is offline",
                got: diff.rollbackRefusal ?? "on"
            )
        }
        await s.shot("review-offline", of: window)
        try await s.step("Wait for the notice that the connection to \(server.name) is lost", within: .seconds(60)) {
        } expect: {
            try s.check(
                linkNotice(of: server.name, in: store) { if case .linkLost = $0 { true } else { false } } != nil,
                "Lost connection to \(server.name) told, in the server category",
                got: "not yet"
            )
        }

        try await s.step("Click the branch button") {
            try s.user.press(try s.ui.titleBranch(in: window).button)
        } expect: {
            let labels = menuLabels(in: window, s: s)
            try s.check(
                labels.contains { $0.hasPrefix("\(server.name) is offline since") },
                "the menu saying \(server.name) is offline",
                got: labels.joined(separator: " | ")
            )
        }
        await s.shot("branch-menu-offline", of: window)
        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(menuLabels(in: window, s: s).isEmpty, "the menu closed", got: "still open")
        }
        try await s.step("Click Merge into main…") {
            let merge = try footerButton("Merge into main…", in: window, s: s)
            try s.check(!merge.isEnabled, "Merge off", got: "on")
            try s.user.click(
                at: merge.convert(NSPoint(x: merge.bounds.midX, y: merge.bounds.midY), to: nil),
                in: window
            )
        } expect: {
            _ = try s.notice("Can't merge: \(server.name) is offline", in: window)
        }
        await s.shot("merge-offline", of: window)
        try await s.step("Click ⌄ beside Merge into main…") {
            try s.user.press(try s.ui.finishButton(in: window).more)
        } expect: {
            for title in ["Push branch", "Delete workspace…"] {
                let item = try s.ui.menuItem(title, in: window)
                try s.check(!item.isAccessibilityEnabled(), "\(title) off", got: "on")
            }
        }
        await s.shot("finish-menu-offline", of: window)
        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(menuLabels(in: window, s: s).isEmpty, "the menu closed", got: "still open")
        }

        try await s.step("Click the line number of \(changed)") {
            let diff = try s.ui.diffView(in: window)
            let scroll = try ReviewWideLineScenario.scrollView(of: diff)
            let document = try s.found(scroll.documentView, "the diff's rows")
            let y = try ReviewWideLineScenario.middle(of: changed, in: diff)
            try s.user.click(at: document.convert(NSPoint(x: 40, y: y), to: nil), in: window)
        } expect: {
            let editor = try editor(in: window, s: s)
            let focused = (window.firstResponder as? NSView)?.isDescendant(of: editor) == true
            try s.check(focused, "the note editor taking the keyboard", got: "\(s.ui.focus(in: window)) focused")
            let texts = UIProbe.subtree(editor).compactMap { ($0 as? NSTextField)?.stringValue }
            try s.check(
                texts.contains { $0.contains("kept on this Mac until \(server.name) is back") },
                "the editor saying where the note waits",
                got: texts.joined(separator: " | ")
            )
        }
        try await s.step("Type “\(text)”") {
            s.user.type(text, in: window)
        } expect: {
            let editor = try editor(in: window, s: s)
            let field = UIProbe.subtree(editor).lazy.compactMap { $0 as? NSTextView }.first
            try ScenarioCheckFailure.requireEqual(field?.string, text, "the note's text")
            // The editor's buttons get their place on its first layout pass, which may come after the text.
            _ = try s.ui.button("Save", in: window, inside: editor)
        }
        await s.shot("note-offline", of: window)
        try await s.step("Press Save") {
            try s.user.press(try s.ui.button("Save", in: window, inside: try editor(in: window, s: s)))
        } expect: {
            let review = try s.found(store.reviews?.store(for: place), "the place's review")
            try s.check(
                review.notebook.notes.map(\.note.text) == [text],
                "the note in Review",
                got: "\(review.notebook.notes.count)"
            )
            try s.check(review.notebook.heldNotes != nil, "the note held on this Mac", got: "sent")
        }

        try await s.step("Press ⇧⌘E (Files)") {
            try s.user.press("e", [.command, .shift], in: window)
        } expect: {
            // The tree of the place's files, which the next step clicks in.
            _ = try s.ui.treeRow(startingWith: file, in: window)
        }
        try await s.step("Click \(file) in the tree") {
            try s.user.press(try s.ui.treeRow(startingWith: file, in: window))
        } expect: {
            let strip = try s.found(strip(in: window), "the offline strip over Files")
            try s.check(
                strip.sentence.hasPrefix("Read-only: no connection to \(server.name) since"),
                "Files read-only",
                got: strip.sentence
            )
            try s.check(!(try s.ui.editorText(in: window).isEditable), "the editor read-only", got: "editable")
            _ = try s.ui.treeRow(startingWith: other, in: window)
        }
        try await s.step("Click \(other) in the tree", within: .seconds(30)) {
            try s.user.press(try s.ui.treeRow(startingWith: other, in: window))
        } expect: {
            let files = try s.ui.files(of: place)
            let shown = try s.found(files.active, "a tab for \(other)")
            guard case .unreadable(let reason) = shown.content else {
                throw ScenarioCheckFailure(expected: "\(other) not opened", actual: "\(shown.content)")
            }
            try ScenarioCheckFailure.requireEqual(reason, "Can't open: \(server.name) is offline", "why")
        }
        await s.shot("files-offline", of: window)
        try await s.step("Right-click \(file) in the tree") {
            try s.user.rightClick(try s.ui.treeRow(startingWith: file, in: window))
        } expect: {
            _ = try s.ui.menuItem("Git", in: window)
        }
        try await s.step("Click Git") {
            try s.user.press(try s.ui.menuItem("Git", in: window))
        } expect: {
            try offlineRollback(in: window, server: server.name, s: s)
        }
        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(!menuLabels(in: window, s: s).contains("Rollback…"), "Git › closed", got: "still open")
        }
        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: window)
        } expect: {
            try s.check(menuLabels(in: window, s: s).isEmpty, "the menu closed", got: "still open")
        }

        try await s.prepare("\(server.name) lets the app's key in again") {
            try await server.comeBack()
        }
        try await s.step("Click Reconnect", within: .seconds(60)) {
            let strip = try s.found(strip(in: window), "the offline strip")
            let link = UIProbe.subtree(strip).compactMap { $0 as? ChromeButton }.first { $0.title == "Reconnect" }
            try s.user.press(try s.found(link, "Reconnect in the strip"))
        } expect: {
            try s.check(store.machines.reached[server.name] != nil, "\(server.name) answering", got: "not yet")
            try s.check(strip(in: window) == nil, "the strip gone", got: "still there")
            let review = try s.found(store.reviews?.store(for: place), "the place's review")
            try s.check(review.notebook.heldNotes == nil, "the note gone to \(server.name)", got: "still held")
            let shown = try s.found(try s.ui.files(of: place).active, "the tab of \(other)")
            try s.check(shown.content == .text, "\(other) opened now", got: "\(shown.content)")
            try s.check(
                linkNotice(of: server.name, in: store) { $0 == .backOnline(machine: server.name) } != nil,
                "\(server.name) is back online told",
                got: "not told"
            )
        }
        try await s.step("Read the notes on \(server.name)", within: .seconds(30)) {
        } expect: {
            let found = try await server.run("grep -rl '\(text)' .drakkar-host | head -n 1")
            try s.check(!found.isEmpty, "the note in the notes of \(server.name)", got: "none")
        }
        await s.shot("back-online", of: window)
        // The next launch finds the server not answering from the start.
        try await s.prepare("\(server.name) refuses the app's key again") {
            try await server.goOffline()
        }
        // ⌘Q while the app still takes it for online waits for its calls until the link is found dead.
        try await s.step("Wait for \(server.name) to go offline", within: .seconds(60)) {
        } expect: {
            try s.check(store.machines.reached[server.name] == nil, "\(server.name) not answering", got: "answering")
        }
        try await s.quitForNextLaunch(from: window)
    }

    /// The button of the Changes panel's last line titled `title`, on screen.
    private static func footerButton(_ title: String, in window: NSWindow, s: ScenarioContext) throws -> ChromeButton {
        let button = s.ui.views(in: window).compactMap { $0 as? ChromeButton }
            .first { $0.title == title && !$0.isHiddenOrHasHiddenAncestor }
        return try s.found(button, title)
    }

    /// The notice of the link of the server named `name` that `matches`, in a stack or the history, of the server
    /// category; `nil` without one.
    private static func linkNotice(
        of name: String,
        in store: AppStore,
        matching matches: (MachineNotice) -> Bool
    ) -> Notice? {
        let notice = store.noticeCenter.firstNotice { content in
            guard case .machine(let news) = content else { return false }
            return matches(news) && news.words.title.contains(name)
        }
        return notice?.category == .server ? notice : nil
    }

    /// The offline strip on screen, `nil` when there is none.
    static func strip(in window: NSWindow) -> OfflineStrip? {
        UIProbe.subtree(window.contentView ?? NSView()).compactMap { $0 as? OfflineStrip }
            .first { !$0.isHiddenOrHasHiddenAncestor }
    }

    /// The labels of the items of the menus open in `window`.
    private static func menuLabels(in window: NSWindow, s: ScenarioContext) -> [String] {
        s.ui.views(in: window).compactMap { $0 as? PopupMenu }.flatMap { UIProbe.subtree($0) }
            .filter { $0.accessibilityRole() == .menuItem }.compactMap { $0.accessibilityLabel() }
    }

    /// Checks the open Git ›'s Rollback… and Adds are off, saying since when `server` does not answer.
    private static func offlineRollback(in window: NSWindow, server: String, s: ScenarioContext) throws {
        let rows = s.ui.views(in: window).compactMap { $0 as? PopupMenu }.flatMap { UIProbe.subtree($0) }
            .filter { $0.accessibilityRole() == .menuItem }
        for title in ["Rollback…", "Add to .gitignore", "Add to .git/info/exclude"] {
            let item = try s.found(rows.first { $0.accessibilityLabel() == title }, "\(title) in the menu")
            try s.check(!item.isAccessibilityEnabled(), "\(title) off", got: "on")
            try s.check(
                item.toolTip?.hasPrefix("\(server) is offline since") == true,
                "\(title) saying \(server) is offline",
                got: item.toolTip ?? "no tip"
            )
        }
    }

    private static func editor(in window: NSWindow, s: ScenarioContext) throws -> NoteEditorView {
        try s.found(s.ui.views(in: window).lazy.compactMap { $0 as? NoteEditorView }.first, "the note editor")
    }
}
#endif
