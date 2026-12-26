#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// A workspace of this Mac moved to a server and back with all it carries: a branch whose index and working copy
/// differ, an untracked file, a `.env` its Copy list takes, a session of Claude Code and a tab of two shells.
///
/// The first move fails where the server cannot lay the workspace out, and nothing is lost: the workspace and its
/// tabs are back on this Mac as they were; Retry moves it once the server can. Move to › This Mac brings it back: the
/// copy on this Mac matches the first, and the server keeps nothing of it. A move left in both journals by a window
/// that quit is ended when the next launch connects; Settings › Machines then finds the server's claude the same as
/// the one this Mac's agents start.
enum WorkspaceMoveScenario {
    static let scenario = Scenario(
        block: .machines,
        covers: ScenarioPaths(
            "Sources/Drakkar/Claude/ThisMacClaude.swift",
            "Sources/DrakkarMachineLink/PlaceSheets+Move.swift",
            "Sources/DrakkarMachineLink/WorkspaceMoveRunner.swift",
            "Sources/DrakkarState/Claude/LocalClaude.swift",
            "Sources/DrakkarState/Machines/MoveCleanupRunner.swift",
            "Sources/DrakkarState/Machines/ProjectStore+WorkspaceMove.swift",
            "Sources/DrakkarState/Sessions/SessionsStore.swift",
            "Sources/DrakkarHost/Move/",
            "Sources/DrakkarHost/Claude/SessionMover.swift",
            "Sources/DrakkarProtocol/Move/",
        ),
        summary:
            "A workspace with staged and unstaged changes, an untracked file, a .env, a Claude session and a split "
            + "tab moves to a Docker server: the first try fails there and loses nothing, Retry moves it, Sessions "
            + "lists its session with the server; Move to › "
            + "This Mac brings it back as it was, the server keeps nothing; a move left in the journals ends at the "
            + "next launch; Settings › Machines says the server's claude is the same as this Mac's",
        launches: 4,
        needsServer: true
    ) { s in
        let server = try await s.prepare("Find the run's server") { try ScenarioServer.ofThisRun() }
        s.ui.exposeSwiftUIAccessibility()
        switch s.launch {
        case 1: try await ServerConnectScenario.connect(server, s: s)
        case 2: try await moveThere(server, s: s)
        case 3: try await moveBack(server, s: s)
        default: try await cleanedUp(server, s: s)
        }
    }

    /// The workspace's branch.
    private static let name = "notes"
    private static let thisMac = "This Mac"

    /// What the scenario keeps between its launches, in its root.
    private struct Kept: Codable {
        /// The workspace as git and its files read before the first move.
        var fingerprint: String
        var session: String
        var transcript: String
    }

    private static func keptFile(_ s: ScenarioContext) -> URL {
        s.root.url.appending(path: "workspace-move.json")
    }

    // MARK: - Second launch

    private static func moveThere(_ server: ScenarioServer, s: ScenarioContext) async throws {
        let store = s.app.store
        let repo = try await s.prepare("sundial on this Mac, its .env ignored") {
            let repo = try await s.disk.makeRepository("sundial")
            try await s.disk.commit("Ignore .env", writing: [".gitignore": ".env\n", "src/app.txt": "one\n"], in: repo)
            return repo
        }
        let folder = try await s.prepare("The same sundial on \(server.name), cloned from this Mac's") {
            let bundle = repo.deletingLastPathComponent().appending(path: "sundial.bundle")
            try await s.disk.git(["bundle", "create", "-q", bundle.path(percentEncoded: false), "--all"], in: repo)
            let bytes = try Data(contentsOf: bundle).base64EncodedString()
            return try await server.run(
                "mkdir -p projects && echo '\(bytes)' | base64 -d > sundial.bundle"
                    + " && git clone -q -b main sundial.bundle projects/sundial && cd projects/sundial && pwd"
            )
        }
        let version = try await s.prepare("Claude Code on \(server.name) as on this Mac, signed in") {
            let version = try s.found(
                try await store.serverPlaces.thisMacMoveAgent(.claude)?.version(),
                "this Mac's claude version"
            )
            _ = try await server.run(plantedClaude(version.description))
            return version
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
        try await s.step("Wait for the place on \(server.name) to be read", within: .seconds(30)) {
        } expect: {
            let place = try s.found(project.places.stores.first, "the store of the place on \(server.name)")
            try s.check(place.workspaceLayout != nil, "its repository read", got: "not yet")
        }
        let workspace = try await newWorkspace(in: project, window: window, s: s)
        let kept = try await fill(workspace, in: project, version: version, s: s)
        try await s.prepare("Both machines copy .env into a workspace") {
            for place in project.placeGroup {
                let shown = place.settings.snapshot()
                place.settings.saveWorkspaceSettings(setup: shown.setup, teardown: nil, copy: [".env"], shown: shown)
            }
        }
        let place = try s.found(project.places.stores.first, "the store of the place on \(server.name)")
        let layout = try s.found(place.workspaceLayout, "where \(server.name) keeps sundial's workspaces")
        let workspaces = layout.workspacesFolder(project: place.project.root).path(percentEncoded: false)
        try await s.prepare("\(server.name) cannot lay a workspace out: its folder of workspaces is read-only") {
            _ = try await server.run("mkdir -p '\(workspaces)' && chmod 555 '\(workspaces)'")
        }
        try await openMove(workspace.name, to: server.name, in: window, s: s)
        await s.shot("move-sheet", of: window)
        try await s.step("Click Move to \(server.name)", within: .seconds(120)) {
            try s.user.press(try s.ui.accessibleButton("Move to \(server.name)", in: window))
        } expect: {
            _ = try s.ui.accessibleButton("Retry", in: window)
            let texts = s.ui.accessibleElements(in: window).map(\.name).joined(separator: " | ")
            try s.check(
                texts.contains("Nothing moved: \(workspace.name) stays on \(thisMac), its tabs reopen here."),
                "the move taken back",
                got: texts
            )
        }
        await s.shot("move-failed", of: window)
        try await s.step("Look at this Mac after the failure", within: .seconds(30)) {
        } expect: {
            try await requireSame(kept.fingerprint, at: workspace.path, s: s)
            try requireSplitTab(of: workspace.path, in: project, s: s)
            try s.check(!sessionFiles(kept.session, s: s).isEmpty, "the session here", got: "gone")
            let left = try await server.run("ls -A '\(workspaces)'")
            try s.check(left.isEmpty, "nothing left on \(server.name)", got: left)
        }
        try await s.prepare("\(server.name) can lay workspaces out again") {
            _ = try await server.run("chmod 755 '\(workspaces)'")
        }
        try await s.step("Click Retry", within: .seconds(120)) {
            try s.user.press(try s.ui.accessibleButton("Retry", in: window))
        } expect: {
            try requireMoved(workspace.name, to: server.name, in: window, s: s)
        }
        await s.shot("moved", of: window)
        var moved: WorkspaceModel?
        try await s.step("Look at both machines", within: .seconds(30)) {
        } expect: {
            moved = try s.found(place.workspaces.first { $0.branch == name }, "\(name) listed on \(server.name)")
            try s.check(!s.disk.exists(workspace.path), "the folder on this Mac gone", got: "still there")
            try requireSplitTab(of: try s.found(moved?.path, "its folder there"), in: place, s: s)
            let left = sessionFiles(kept.session, s: s).map { $0.path(percentEncoded: false) }
            try s.check(left.isEmpty, "the session gone from this Mac", got: left.joined(separator: ", "))
        }
        let there = try s.found(moved?.path, "the workspace on \(server.name)")
        try await s.step("Read the workspace and its session on \(server.name)", within: .seconds(30)) {
        } expect: {
            try ScenarioCheckFailure.requireEqual(
                try await server.run(fingerprintScript(there.path(percentEncoded: false))),
                kept.fingerprint,
                "the workspace on \(server.name) as it was on this Mac"
            )
            let session = try await server.run(
                "cat $(find ~/.drakkar-host/claude/config/projects -name '\(kept.session).jsonl')"
            )
            try ScenarioCheckFailure.requireEqual(session, kept.transcript, "its session there")
        }
        try await s.step("Press ⌘2: the moved session lists with \(server.name)", within: .seconds(30)) {
            try s.user.press("2", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.shownStore.viewState.mode, .sessions, "the mode")
            _ = try s.ui.drawnRow("draft the notes", inListLabeled: "Sessions", in: window)
            let marks = try s.found(s.app.delegate.hooks.machines, "the machines' labels")
            try ScenarioCheckFailure.requireEqual(
                marks.machine(of: .session(kept.session))?.name,
                server.name,
                "the session's machine"
            )
        }
        await s.shot("sessions", of: window)
        try await s.step("Press ⌘1") {
            try s.user.press("1", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.shownStore.viewState.mode, .workspaces, "the mode")
        }
        try await s.quitForNextLaunch(from: window)
    }

    /// A workspace of this Mac with a shell tab, its first New workspace answered with Nothing to set up.
    private static func newWorkspace(in project: ProjectStore, window: NSWindow, s: ScenarioContext) async throws
        -> WorkspaceModel
    {
        try await s.prepare("A workspace of this Mac with a shell tab") {
            await project.creations.newWorkspace(NewWorkspaceRequest(branchName: name, agent: .shell))
        }
        let question = "Set up workspaces for sundial?"
        try await s.step("Look at the question") {
        } expect: {
            _ = try s.ui.requireDialog(question, in: window)
        }
        var made: WorkspaceModel?
        try await s.step("Click Nothing to set up", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog(question, in: window)
            try s.user.press(try s.ui.button("Nothing to set up", in: window, inside: dialog))
        } expect: {
            let workspace = try s.found(project.workspaces.first { $0.branch == name }, "the new workspace")
            try s.check(!project.isPreparing(workspace), "it set up", got: "still preparing")
            made = workspace
        }
        return try s.found(made, "the new workspace")
    }

    /// Stages a change and makes another over it, adds an untracked file, a `.env` and a session, and splits the tab.
    private static func fill(
        _ workspace: WorkspaceModel,
        in project: ProjectStore,
        version: ClaudeVersion,
        s: ScenarioContext
    ) async throws -> Kept {
        let path = workspace.path
        try await s.prepare("In \(name): a staged change and another over it, an untracked file, a .env") {
            try Data("two\n".utf8).write(to: path.appending(path: "src/app.txt"))
            try await s.disk.git(["add", "src/app.txt"], in: path)
            try Data("three\n".utf8).write(to: path.appending(path: "src/app.txt"))
            try Data("draft\n".utf8).write(to: path.appending(path: "notes.txt"))
            try Data("TOKEN=moves-along\n".utf8).write(to: path.appending(path: ".env"))
        }
        let session = UUID().uuidString.lowercased()
        let transcript = try await s.prepare("A session of Claude Code in \(name), without a tab") {
            try writeTranscript(session, cwd: path, version: version, s: s)
        }
        try await s.step("Split \(name)'s shell tab") {
            let tab = try s.found(project.tabState.tab(for: workspace), "the shell tab of \(name)")
            _ = try s.found(project.tabState.split(.sideBySide, kind: .shell, in: tab), "the split")
        } expect: {
            try requireSplitTab(of: path, in: project, s: s)
        }
        let fingerprint = try await s.prepare("What git and the files read in \(name)") {
            try await shell(fingerprintScript(path.path(percentEncoded: false)))
        }
        let kept = Kept(fingerprint: fingerprint, session: session, transcript: transcript)
        try JSONEncoder().encode(kept).write(to: keptFile(s))
        return kept
    }

    // MARK: - Third launch

    private static func moveBack(_ server: ScenarioServer, s: ScenarioContext) async throws {
        let store = s.app.store
        let kept = try JSONDecoder().decode(Kept.self, from: Data(contentsOf: keptFile(s)))
        var found: (place: ProjectStore, workspace: WorkspaceModel)?
        try await s.step("Wait for \(name) on \(server.name) to come back", within: .seconds(60)) {
        } expect: {
            let project = try s.found(store.appWindows.projects.first, "sundial open again")
            let place = try s.found(project.places.stores.first, "the store of the place on \(server.name)")
            let workspace = try s.found(place.workspaces.first { $0.branch == name }, "\(name) on \(server.name)")
            try requireSplitTab(of: workspace.path, in: place, s: s)
            found = (place, workspace)
        }
        let (place, workspace) = try s.found(found, "\(name) on \(server.name)")
        let project = place.tabStore
        let window = try s.ui.projectWindow(of: project.project.root)
        let there = workspace.path.path(percentEncoded: false)
        try await openMove(workspace.name, to: thisMac, in: window, s: s)
        await s.shot("move-back-sheet", of: window)
        try await s.step("Click Move to \(thisMac)", within: .seconds(120)) {
            try s.user.press(try s.ui.accessibleButton("Move to \(thisMac)", in: window))
        } expect: {
            try requireMoved(workspace.name, to: thisMac, in: window, s: s)
        }
        await s.shot("moved-back", of: window)
        var back: WorkspaceModel?
        try await s.step("Look at both machines", within: .seconds(30)) {
        } expect: {
            back = try s.found(project.workspaces.first { $0.branch == name }, "\(name) listed on this Mac")
            let path = try s.found(back?.path, "its folder here")
            try requireSplitTab(of: path, in: project, s: s)
            try await requireSame(kept.fingerprint, at: path, s: s)
            let file = try s.found(sessionFiles(kept.session, s: s).first, "its session back on this Mac")
            try ScenarioCheckFailure.requireEqual(
                try String(contentsOf: file, encoding: .utf8),
                kept.transcript + "\n",
                "its session back on this Mac"
            )
            // Claude Code names the folder after the real path of its folder: /var is /private/var.
            let folder = ProjectFolderName.encode(PathKey.realIfPresent(path) ?? PathKey.normalized(path))
            try s.check(
                file.deletingLastPathComponent().lastPathComponent == folder,
                "in the folder of its new path, \(folder)",
                got: file.path(percentEncoded: false)
            )
            let gone = try await server.run(
                "test -e '\(there)' && echo folder; find ~/.drakkar-host/claude/config/projects -name '\(kept.session)*'"
            )
            try s.check(gone.isEmpty, "nothing of it left on \(server.name)", got: gone)
            try s.check(!place.workspaces.contains { $0.branch == name }, "not listed there", got: "still listed")
        }
        let path = try s.found(back?.path, "\(name) on this Mac")
        try await s.prepare("A window quits in the middle of moving \(name): its journal stays on this Mac") {
            let move = HostWorkspaceMove(client: store.machines.thisMac.client)
            _ = try await move.prepare(UUID(), workspace: path, copy: [".env"])
            let listed = try await move.list()
            try s.check(listed.count == 1, "one move in this Mac's journals", got: "\(listed.count)")
        }
        try await s.quitForNextLaunch(from: window)
    }

    // MARK: - Fourth launch

    private static func cleanedUp(_ server: ScenarioServer, s: ScenarioContext) async throws {
        let store = s.app.store
        let kept = try JSONDecoder().decode(Kept.self, from: Data(contentsOf: keptFile(s)))
        try await s.step("Wait for \(server.name) to answer", within: .seconds(60)) {
        } expect: {
            _ = try s.found(store.machines.reached[server.name], "\(server.name) answering")
        }
        try await s.step("Look at the journals once both machines answer", within: .seconds(30)) {
        } expect: {
            let listed = try await HostWorkspaceMove(client: store.machines.thisMac.client).list()
            try s.check(listed.isEmpty, "the move taken back", got: "\(listed.count) in this Mac's journals")
            let project = try s.found(store.appWindows.projects.first, "sundial open again")
            let workspace = try s.found(project.workspaces.first { $0.branch == name }, "\(name) on this Mac")
            try await requireSame(kept.fingerprint, at: workspace.path, s: s)
        }
        try await sameClaude(on: server, s: s)
    }

    /// Settings › Machines compares the server's claude with the one this Mac's agents start, not another on the Mac:
    /// the same version, nothing to update.
    private static func sameClaude(on server: ScenarioServer, s: ScenarioContext) async throws {
        let store = s.app.store
        let version = try await s.prepare("This Mac's agents' claude, the one planted on \(server.name)") {
            try s.found(try await store.serverPlaces.thisMacMoveAgent(.claude)?.version(), "this Mac's claude version")
        }
        let window = try s.ui.projectWindow(of: try s.found(store.appWindows.projects.first, "sundial").id)
        var shown: NSWindow?
        try await s.step("Press ⌘, (Settings…)") {
            try s.user.press(",", .command, in: window)
        } expect: {
            let found = try s.ui.settingsWindow()
            _ = try s.ui.accessibleButton("Machines", in: found)
            shown = found
        }
        let settings = try s.found(shown, "the Settings window")
        try await s.step("Click Machines") {
            try s.user.press(try s.ui.accessibleButton("Machines", in: settings))
        } expect: {
            _ = try s.ui.accessibleButton(server.name, in: settings)
        }
        try await s.step("Click \(server.name)", within: .seconds(30)) {
            try s.user.press(try s.ui.accessibleButton(server.name, in: settings))
        } expect: {
            let same = "\(version) · same as this Mac"
            try s.check(s.ui.showsText(same, in: settings), "“\(same)”", got: s.ui.summary(of: settings))
            try s.check(
                !s.ui.showsText(startingWith: "Updating to ", in: settings),
                "no update of \(server.name)'s claude",
                got: "Updating to …"
            )
        }
    }

    // MARK: - Steps

    /// Opens the Move sheet of the workspace `workspace` to `machine` from its row menu.
    private static func openMove(_ workspace: String, to machine: String, in window: NSWindow, s: ScenarioContext)
        async throws
    {
        try await s.step("Look at \(workspace)", within: .seconds(30)) {
        } expect: {
            let row = try s.ui.workspaceRow(workspace, in: window)
            try s.check(UIProbe.isOnScreen(row), "the \(workspace) row laid out", got: "not yet")
        }
        try await s.step("Right-click \(workspace)") {
            try s.user.rightClick(try s.ui.workspaceRow(workspace, in: window))
        } expect: {
            _ = try s.ui.menuItem("Move to", in: window)
        }
        try await s.step("Click Move to") {
            try s.user.press(try s.ui.menuItem("Move to", in: window))
        } expect: {
            _ = try s.ui.menuItem(machine, in: window)
        }
        try await s.step("Click \(machine)", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem(machine, in: window))
        } expect: {
            _ = try s.ui.accessibleButton("Move to \(machine)", in: window)
            _ = try s.ui.accessibleButton("Cancel", in: window)
        }
    }

    /// The sheet says the move is done: Close alone, no Retry.
    private static func requireMoved(_ workspace: String, to machine: String, in window: NSWindow, s: ScenarioContext)
        throws
    {
        let texts = s.ui.accessibleElements(in: window).map(\.name).joined(separator: " | ")
        try s.check(s.ui.accessibleButtons("Retry", in: window).isEmpty, "no failure", got: texts)
        // Done with nothing more to say: the sheet goes, a notice tells the move.
        try s.check(s.ui.accessibleButtons("Cancel", in: window).isEmpty, "the sheet gone", got: texts)
        try s.check(s.ui.accessibleButtons("Close", in: window).isEmpty, "the sheet gone", got: texts)
        _ = try s.notice("\(workspace) moved to \(machine)", in: window)
    }

    /// The workspace at `path` has one tab of two shells side by side, each in the workspace's folder.
    private static func requireSplitTab(of path: URL, in store: ProjectStore, s: ScenarioContext) throws {
        let tabs = store.tabs.filter { $0.workspacePath == path }
        try s.check(tabs.count == 1, "one tab", got: "\(tabs.count)")
        let panes = tabs[0].orderedPanes
        try s.check(panes.map(\.kind) == [.shell, .shell], "two shells", got: "\(panes.map(\.kind))")
        let folders = panes.map { PathKey.normalized($0.directory) }
        try s.check(
            folders.allSatisfy { $0 == PathKey.normalized(path) },
            "both in \(path.path(percentEncoded: false))",
            got: folders.joined(separator: ", ")
        )
    }

    /// The workspace at `path` on this Mac reads as `fingerprint`.
    private static func requireSame(_ fingerprint: String, at path: URL, s: ScenarioContext) async throws {
        try ScenarioCheckFailure.requireEqual(
            try await shell(fingerprintScript(path.path(percentEncoded: false))),
            fingerprint,
            "the workspace as it was"
        )
    }

    // MARK: - Files

    /// What git and the moved files read in the workspace at `path`: its branch and commit, the staged and unstaged
    /// diffs, the status of what git tracks and does not, and the untracked and ignored files' text.
    private static func fingerprintScript(_ path: String) -> String {
        "cd '\(path)' && git branch --show-current && git rev-parse HEAD && git diff --cached && echo '--' "
            + "&& git diff && echo '--' && git status --porcelain=v2 --untracked-files=all && echo '--' "
            + "&& cat notes.txt .env"
    }

    /// Runs `script` with this Mac's shell.
    private static func shell(_ script: String) async throws -> String {
        let result = try await SystemProcessRunner().run(
            ProcessRequest(executable: "/bin/sh", arguments: ["-c", script], timeout: .seconds(20))
        )
        guard result.succeeded else {
            throw ScenarioCheckFailure(expected: "`\(script)` to succeed", actual: result.stderrText)
        }
        return result.stdoutText.trimmingCharacters(in: .newlines)
    }

    /// This Mac's Claude Code of the scenario, whose folder of projects holds the sessions.
    private static func claude(_ s: ScenarioContext) -> ClaudeFolders {
        ClaudeFolders(root: s.root.home.appending(path: "claude", directoryHint: .isDirectory))
    }

    /// The transcripts of `session` this Mac's Claude Code has, in any project's folder.
    private static func sessionFiles(_ session: String, s: ScenarioContext) -> [URL] {
        let projects = claude(s).projects
        let folders = (try? FileManager.default.contentsOfDirectory(atPath: projects.path(percentEncoded: false))) ?? []
        return folders.map {
            projects.appending(path: $0, directoryHint: .isDirectory).appending(path: "\(session).jsonl")
        }
        .filter { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }
    }

    /// Writes a session's transcript of two lines as Claude Code keeps it.
    ///
    /// - Returns: Its text, without the last line break.
    private static func writeTranscript(_ session: String, cwd: URL, version: ClaudeVersion, s: ScenarioContext)
        throws -> String
    {
        let path = PathKey.plain(cwd)
        let user: [String: Any] = [
            "type": "user", "uuid": "u-1", "parentUuid": NSNull(), "sessionId": session, "cwd": path,
            "version": version.description, "message": ["role": "user", "content": "draft the notes"],
        ]
        let assistant: [String: Any] = [
            "type": "assistant", "uuid": "a-1", "parentUuid": "u-1", "sessionId": session, "cwd": path,
            "message": ["role": "assistant", "type": "message", "content": [["type": "text", "text": "Drafted."]]],
        ]
        let lines = try [user, assistant].map { record in
            String(bytes: try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]), encoding: .utf8)
                ?? ""
        }
        let file = claude(s).projects.appending(path: ProjectFolderName.encode(path), directoryHint: .isDirectory)
            .appending(path: "\(session).jsonl")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: file)
        return lines.joined(separator: "\n")
    }

    /// A Claude Code of `version` for the server's host, signed in: the fixture has no curl to download one, and the
    /// moves start no agent there.
    private static func plantedClaude(_ version: String) -> String {
        let program = """
            #!/bin/sh
            case "$1" in
            --version) echo '\(version) (Claude Code)' ;;
            auth) echo '{"loggedIn":true,"authMethod":"claude.ai"}' ;;
            *) exit 1 ;;
            esac
            """
        let encoded = Data(program.utf8).base64EncodedString()
        return "for platform in linux-arm64-musl linux-x64-musl linux-arm64 linux-x64; do "
            + "folder=~/.drakkar-host/claude/versions/\(version)/$platform && mkdir -p $folder "
            + "&& echo '\(encoded)' | base64 -d > $folder/claude && chmod 755 $folder/claude; done"
    }
}
#endif
