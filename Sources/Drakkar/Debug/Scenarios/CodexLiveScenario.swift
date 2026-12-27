#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// The user's own Codex in a tab, on their account: a few short turns of the cheapest model in a scratch project.
///
/// It goes only by name, before an update of the pinned facts of Codex: what `Scripts/fake-codex.sh` plays is what Codex
/// did here.
enum CodexLiveScenario {
    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths("Sources/DrakkarHost/Codex/"),
        summary:
            "The user's Codex, five short turns of gpt-6-luna: an answer, an edit and a commit it asks for, Esc, a killed "
            + "server and Restart",
        otherAgents: [.codex],
        timeLimit: .seconds(400)
    ) { s in
        let repo = try await s.prepare("Make kiwi, and let its tabs run the user's Codex") {
            try await useProgramOfUser(s, trustingFolder: false)
            return try await s.disk.makeGitRepository("kiwi")
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        let codex = try await CodexTabScenario.open(.codex, banner: "›", in: project, window: window, s: s)
        var session: String?
        try await s.step("Look at the tab before any prompt", within: .seconds(20)) {
        } expect: {
            session = try s.found(codex.sessionID, "its session")
            _ = try s.ui.label("GPT-6-Luna · low", in: window)
            try CodexTabScenario.requireStatus(.idle, of: codex, s: s)
        }
        await s.shot("live-opened", of: window)

        try await write("Reply with the word KIWI and nothing else.", until: .done, in: codex, window: window, s: s)
        try s.check(codex.lastTurnEnd?.message == "KIWI", "KIWI", got: codex.lastTurnEnd?.message ?? "nothing")

        let edit = "Use apply_patch to add the file note.txt with the one line: hello. Then reply DONE."
        try await write(edit, until: .needsYou, in: codex, window: window, s: s)
        try s.check(codex.ask?.verb == .edit, "a question about an edit", got: codex.ask?.line ?? "none")
        await s.shot("live-asks", of: window)
        try await s.step("Press y", within: .seconds(60)) {
            s.user.pressInFocus("y", [], in: window)
        } expect: {
            try CodexTabScenario.requireStatus(.done, of: codex, s: s)
            let note = repo.appending(path: "note.txt").path(percentEncoded: false)
            try s.check(FileManager.default.fileExists(atPath: note), "note.txt", got: "no file")
        }

        let commit = "Commit note.txt with git, message: note. Ask for leave when the sandbox stops you."
        try await write(commit, until: .needsYou, in: codex, window: window, s: s)
        try s.check(codex.ask?.verb == .run, "a question about a command", got: codex.ask?.line ?? "none")
        await s.shot("live-asks-commit", of: window)
        try await s.step("Press Esc: no commit", within: .seconds(20)) {
            s.user.pressInFocus("\u{1B}", [], in: window)
        } expect: {
            try CodexTabScenario.requireStatus(.idle, of: codex, s: s)
        }

        try await write("Run the command: sleep 45", until: .working, in: codex, window: window, s: s)
        try await s.step("Once it runs, press Esc", within: .seconds(30)) {
        } expect: {
            try s.check(codex.statusDetail?.contains("sleep") == true, "sleep", got: codex.statusDetail ?? "nothing")
        }
        try await s.step("Press Esc", within: .seconds(20)) {
            s.user.pressInFocus("\u{1B}", [], in: window)
        } expect: {
            try CodexTabScenario.requireStatus(.idle, of: codex, s: s)
        }

        let support = LaunchEnvironment.scenarioFolder(root: s.root.url).url
        let sockets = CodexSockets(temporary: FileManager.default.temporaryDirectory, support: support)
        let record = sockets.path(of: .process, ofPane: codex.agentID)
        try await s.step("Its server is killed", within: .seconds(20)) {
            let text = try? String(contentsOfFile: record, encoding: .utf8)
            if let server = text.flatMap({ Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) }) {
                kill(server, SIGKILL)
            }
        } expect: {
            _ = try s.ui.button("Restart", in: window)
        }
        await s.shot("live-server-killed", of: window)
        try await s.step("Click Restart", within: .seconds(20)) {
            try s.user.press(try s.ui.button("Restart", in: window))
        } expect: {
            try CodexTabScenario.requireStatus(.idle, of: codex, s: s)
            try s.check(codex.exit == nil && !codex.isStarting, "a running agent", got: "none")
        }
        let question = "Which fruit did I first ask you to name? One word."
        try await write(question, until: .done, in: codex, window: window, s: s)
        try s.check(codex.sessionID == session, "the same session", got: codex.sessionID ?? "none")
        let answer = codex.lastTurnEnd?.message ?? "nothing"
        try s.check(answer.uppercased().contains("KIWI"), "KIWI", got: answer)
        await s.shot("live-resumed", of: window)
    }

    static func useProgramOfUser(_ s: ScenarioContext, trustingFolder: Bool) async throws {
        var settings = s.app.store.settings
        let program = try program(in: s.root.url, trustingFolder: trustingFolder)
        settings.agentPaths[.codex] = program.path(percentEncoded: false)
        await s.app.store.appSettings.save(settings)
        let check = await s.app.store.agentPrograms.check(.codex, .full)
        try s.check(check.found != nil, "the user's Codex", got: "\(check)")
    }

    static func write(
        _ prompt: String,
        until status: AgentStatus,
        in codex: PaneModel,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let before = codex.lastTurnEnd?.date
        try await s.step("Write: \(prompt)", within: .seconds(90)) {
            try s.ui.terminal(of: codex).sendText(prompt, submit: true)
        } expect: {
            try CodexTabScenario.requireStatus(status, of: codex, s: s)
            if status == .done { try s.check(codex.lastTurnEnd?.date != before, "a new end of turn", got: "the last") }
        }
    }

    /// The user's own Codex with their own folder, which a scenario's `HOME` hides, on the cheapest model.
    private static func program(in root: URL, trustingFolder: Bool) throws -> URL {
        let home = NSHomeDirectoryForUser(NSUserName()) ?? NSHomeDirectory()
        let script = root.appending(path: "users-codex", directoryHint: .notDirectory)
        let text = """
            #!/bin/bash
            export HOME=\(ShellQuote.word(home))
            unset CODEX_HOME
            for word in "$@"; do
              if [ "$word" = app-server ]; then
                # Without it the question of trust would write the scenario's folder to the user's settings.
                trust="projects={\\"$(pwd -P)\\"={trust_level=\\"\(trustingFolder ? "trusted" : "untrusted")\\"}}"
                set -- -c "$trust" -c 'model="gpt-6-luna"' -c 'model_reasoning_effort="low"' "$@"
                break
              fi
            done
            exec "$HOME/.local/bin/codex" "$@"

            """
        try Data(text.utf8).write(to: script)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: script.path(percentEncoded: false)
        )
        return script
    }
}
#endif
