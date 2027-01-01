#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// A tab of Codex beside one of Claude in the same folder: `Scripts/fake-codex.sh` runs its server, its window and
/// Drakkar's hooks, so every status comes the way the real one's does.
enum CodexTabScenario {
    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/DrakkarModel/Codex/",
            "Sources/DrakkarHost/Codex/",
            "Sources/DrakkarServices/Codex/",
            "Sources/Drakkar/Codex/",
            "Sources/DrakkarHost/Agents/EngineTurns.swift",
            "Sources/DrakkarState/Agents/ProjectStore+AgentText.swift",
            "Scripts/fake-codex.sh",
            "Scripts/fake-codex.py",
        ),
        summary:
            "+ opens Codex, whose session is known before its first prompt and which gets the project's skills; a command it asks for shows needs you and "
            + "what for, y sets it to work and done, and the context it took shows below; Esc leaves it idle, a failed turn shows its error; its server "
            + "dies: the tab ends over Restart, which goes on with the session; a Claude tab in the same folder keeps "
            + "its own status; the next launch resumes Codex's session",
        launches: 2,
        otherAgents: [.codex]
    ) { s in
        if s.launch == 1 {
            try await firstLaunch(s)
        } else {
            try await nextLaunch(s)
        }
    }

    private static func firstLaunch(_ s: ScenarioContext) async throws {
        let repo = try await s.prepare("Make shop with a skill of its own") {
            let repo = try await s.disk.makeGitRepository("shop")
            let skill = "---\nname: tidy\ndescription: Tidies the shop.\n---\n"
            try s.disk.write(skill, to: ".claude/skills/tidy/SKILL.md", in: repo)
            return repo
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        let codex = try await open(.codex, banner: "Fake codex", in: project, window: window, s: s)
        var session: String?
        try await s.step("Look at the new tab before any prompt") {
        } expect: {
            session = try s.found(codex.sessionID, "its session")
            try requireStatus(.idle, of: codex, s: s)
            _ = try s.ui.label("GPT-6-Luna · low", in: window)
        }
        await s.shot("codex-opened", of: window)

        try await s.step("Ask the server which folders of skills it was given") {
            s.user.type("skills\n", in: window)
        } expect: {
            try requireScreen(".claude/skills", of: codex, s: s)
        }
        try await asks(codex, window: window, s: s)
        try await interruptedAndFailed(codex, window: window, s: s)
        try await besideClaude(codex, window: window, project: project, s: s)
        try await crashed(codex, session: session, window: window, s: s)
        try await s.quitForNextLaunch(from: window)
    }

    private static func asks(_ codex: PaneModel, window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Ask for a command Codex needs leave for") {
            s.user.type("run git push\n", in: window)
        } expect: {
            try requireStatus(.needsYou, of: codex, s: s)
            try ScenarioCheckFailure.requireEqual(codex.ask?.line, "Asks to run · git push", "what it asks")
        }
        await s.shot("codex-asks", of: window)
        let project = try s.found(s.app.store.appWindows.projects.first, "the project")
        let review = try s.found(s.app.store.reviews?.store(for: project), "its review")
        let note = "yes, and rename it"
        try await s.step("Send a note of Review that starts with y: it is no answer to the question") {
            review.review(project.main)
            let place = ReviewNotesPlace(copy: project.main)
            _ = review.notebook.addNote(
                path: "README.md",
                line: 1,
                onRemovedLine: false,
                code: "shop",
                text: note,
                at: place
            )
            Task { await review.notebook.sendNotes(to: codex) }
        } expect: {
            try s.check(review.notebook.notesMarkdown == nil, "the note taken", got: "still in Review")
            try requireStatus(.needsYou, of: codex, s: s)
        }
        try await s.step("Answer y") {
            s.user.type("y\n", in: window)
        } expect: {
            try requireScreen("Ran git push.", of: codex, s: s)
        }
        try await s.step("Wait for the note's own turn after the answered one") {
        } expect: {
            try requireScreen(note, of: codex, s: s)
            try requireStatus(.done, of: codex, s: s)
            _ = try s.ui.label("GPT-6-Luna · low · 19% of 258K", in: window)
        }
        await s.shot("codex-context", of: window)
    }

    private static func interruptedAndFailed(_ codex: PaneModel, window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Give it long work") {
            s.user.type("work\n", in: window)
        } expect: {
            try requireStatus(.working, of: codex, s: s)
            try requireScreen("Working.", of: codex, s: s)
        }
        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1B}", [], in: window)
            s.user.type("\n", in: window)
        } expect: {
            try requireScreen("Interrupted.", of: codex, s: s)
            try requireStatus(.idle, of: codex, s: s)
        }
        try await s.step("Give it a turn its model fails") {
            s.user.type("fail\n", in: window)
        } expect: {
            try requireStatus(.error, of: codex, s: s)
            let failure = codex.statusDetail ?? "no failure"
            try s.check(failure.contains("high demand"), "Codex's own words", got: failure)
        }
    }

    private static func besideClaude(
        _ codex: PaneModel,
        window: NSWindow,
        project: ProjectStore,
        s: ScenarioContext
    ) async throws {
        let claude = try await open(
            .claude,
            banner: FakeClaude.banner,
            in: project,
            window: window,
            s: s
        )
        try await s.prepare("Claude works (UserPromptSubmit)") {
            for name in [ClaudeHookEvent.Name.sessionStart, .userPromptSubmit] {
                s.app.store.handle(
                    ClaudeHookEvent(name: name, sessionID: claude.sessionID ?? "", agentID: claude.agentID)
                )
            }
        }
        try await s.step("Look at both agents of the folder") {
        } expect: {
            try requireStatus(.working, of: claude, s: s)
            try requireStatus(.error, of: codex, s: s)
            try ScenarioCheckFailure.requireEqual(claude.directory, codex.directory, "their folder")
        }
        try await s.step("Press ⇧⌘[ (Previous Tab)") {
            try s.user.press("{", .command, in: window)
        } expect: {
            try s.requireTyping(into: codex, in: window)
        }
        try await s.step("Write to Codex") {
            s.user.type("hello\n", in: window)
        } expect: {
            try requireStatus(.done, of: codex, s: s)
            try requireStatus(.working, of: claude, s: s)
        }
        await s.shot("codex-beside-claude", of: window)
        try await s.prepare("Claude ends its turn (Stop), so quitting asks nothing") {
            s.app.store.handle(
                ClaudeHookEvent(name: .stop, sessionID: claude.sessionID ?? "", agentID: claude.agentID)
            )
        }
    }

    private static func crashed(
        _ codex: PaneModel,
        session: String?,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        try await s.step("Codex's server dies") {
            s.user.type("crash\n", in: window)
        } expect: {
            try requireScreen("The Codex server of this tab stopped.", of: codex, s: s)
            _ = try s.ui.button("Restart", in: window)
        }
        await s.shot("codex-server-died", of: window)
        try await s.step("Click Restart: the same session goes on") {
            try s.user.press(try s.ui.button("Restart", in: window))
        } expect: {
            try s.check(codex.exit == nil, "a running agent", got: "ended")
            try requireScreen("Fake codex", of: codex, s: s)
            try requireStatus(.idle, of: codex, s: s)
            try ScenarioCheckFailure.requireEqual(codex.sessionID, session, "its session")
            _ = try s.ui.label("GPT-6-Luna · low · 32% of 258K", in: window)
        }
        try await s.step("Write to it") {
            s.user.type("hello again\n", in: window)
        } expect: {
            try requireScreen("Fake codex: hello again", of: codex, s: s)
            try requireStatus(.done, of: codex, s: s)
            try ScenarioCheckFailure.requireEqual(codex.sessionID, session, "its session")
        }
        let record = s.root.url.appending(path: "codex-session", directoryHint: .notDirectory)
        try await s.prepare("Remember the session for the next launch") {
            try Data((codex.sessionID ?? "").utf8).write(to: record)
        }
    }

    private static func nextLaunch(_ s: ScenarioContext) async throws {
        let record = s.root.url.appending(path: "codex-session", directoryHint: .notDirectory)
        let session = try String(contentsOf: record, encoding: .utf8)
        try await s.step("Drakkar brings Codex's tab back on its session") {
        } expect: {
            let panes = s.app.store.appWindows.projects.flatMap(\.openTabs).flatMap(\.orderedPanes)
            let codex = try s.found(panes.first { $0.kind == .codex }, "a Codex pane")
            try ScenarioCheckFailure.requireEqual(codex.sessionID, session, "its session")
            try requireScreen(session, of: codex, s: s)
            try requireStatus(.idle, of: codex, s: s)
        }
    }

    // MARK: - Parts

    static func open(
        _ kind: AgentKind,
        banner: String,
        in project: ProjectStore,
        window: NSWindow,
        s: ScenarioContext
    ) async throws -> PaneModel {
        let row = kind.displayName
        try await waitUntilFound(kind, s: s)
        try await s.step("Press ⌘T") {
            try s.user.press("t", .command, in: window)
        } expect: {
            _ = try s.ui.menuItem(row, in: window)
        }
        var opened: PaneModel?
        try await s.step("Click \(row)", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem(row, in: window))
        } expect: {
            let tab = try s.found(project.activeTab, "a tab in front")
            try ScenarioCheckFailure.requireEqual(tab.primaryKind, kind, "what the tab runs")
            let pane = try s.found(tab.agentPane, "its pane")
            try requireScreen(banner, of: pane, s: s)
            opened = pane
        }
        return try s.found(opened, "the \(row) pane")
    }

    static func waitUntilFound(_ kind: AgentKind, s: ScenarioContext) async throws {
        try await s.step("Wait for the look at the programs of the launch", within: .seconds(30)) {
        } expect: {
            let isFound = s.app.store.agentPrograms.isInstalled(kind)
            try s.check(isFound, "\(kind.displayName) found", got: "not looked for yet")
        }
    }

    static func requireStatus(_ status: AgentStatus, of pane: PaneModel, s: ScenarioContext) throws {
        try ScenarioCheckFailure.requireEqual(pane.displayStatus, status, "the status of \(pane.kind.displayName)")
    }

    private static func requireScreen(_ text: String, of pane: PaneModel, s: ScenarioContext) throws {
        let screen = try s.ui.screen(of: pane)
        try s.check(screen.contains(text), "“\(text)” in the pane", got: s.tail(screen))
    }
}
#endif
