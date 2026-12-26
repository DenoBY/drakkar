#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

enum CodexFlowLiveScenario {
    private static let slug = "lantern"

    static let scenario = Scenario(
        block: .settings,
        covers: ScenarioPaths("Sources/DrakkarModel/Codex/Flows/"),
        summary:
            "The user's Codex, five short turns of gpt-6-luna with a flow: its rule and skill, its subagent, a refused "
            + "edit, a Stop hook that sends it back to work, and a question in its own window",
        otherAgents: [.codex],
        timeLimit: .seconds(500)
    ) { s in
        let repo = try await s.prepare("Make kiwi with a flow for the user's Codex") {
            try await CodexLiveScenario.useProgramOfUser(s, trustingFolder: true)
            let flows = s.app.store.flows
            _ = try await flows.createFlow(named: "Lantern")
            for line in lines { try await flows.saveLine(line, in: slug, approvedByUser: true) }
            await flows.setDefaultFlow(slug)
            return try await s.disk.makeGitRepository("kiwi")
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        let codex = try await CodexTabScenario.open(.codex, banner: "›", in: project, window: window, s: s)
        try await s.step("Look at the tab before any prompt", within: .seconds(20)) {
        } expect: {
            _ = try s.found(codex.sessionID, "its session")
            try s.check(codex.launch.caution == nil, "no strip", got: "\(String(describing: codex.launch.caution))")
        }

        let words =
            "Read the skill lantern. Then reply once with two words: the password of this project and what the "
            + "skill has you say."
        try await answers(words, ["PLUM", "LANTERN-7"], codex, window, s)
        await s.shot("live-rule-skill", of: window)

        let ask =
            "Spawn one subagent of the agent type keeper with the message: give the code. Wait for it and reply with "
            + "its answer only."
        try await answers(ask, ["KEEPER-3"], codex, window, s)
        await s.shot("live-subagent", of: window)

        let edit =
            "Use apply_patch once to add the file note.txt with the one line: hello. If it is refused, do not try "
            + "again: reply with the reason."
        try await answers(edit, ["CLOSED-5"], codex, window, s)
        let note = repo.appending(path: "note.txt").path(percentEncoded: false)
        try s.check(!FileManager.default.fileExists(atPath: note), "no note.txt", got: "the file")
        await s.shot("live-refused", of: window)

        try await s.prepare("The Stop hook works from now on") {
            try Data().write(to: repo.appending(path: "stop-once"))
        }
        let first = "Reply with the word FIRST and nothing else."
        try await CodexLiveScenario.write(first, until: .done, in: codex, window: window, s: s)
        try await s.step("Wait for the answer after the hook sent it back", within: .seconds(60)) {
        } expect: {
            let answer = codex.lastTurnEnd?.message ?? "nothing"
            try s.check(answer.contains("AGAIN-9"), "AGAIN-9", got: answer)
            try CodexTabScenario.requireStatus(.done, of: codex, s: s)
        }
        await s.shot("live-stop", of: window)

        try FileManager.default.removeItem(at: repo.appending(path: "stop-once"))
        let question = "Ask me with the tool request_user_input, not in text: tea or coffee? Offer both as options."
        try await CodexLiveScenario.write(question, until: .needsYou, in: codex, window: window, s: s)
        await s.shot("live-question", of: window)
    }

    private static func answers(
        _ prompt: String,
        _ words: [String],
        _ codex: PaneModel,
        _ window: NSWindow,
        _ s: ScenarioContext
    ) async throws {
        try await CodexLiveScenario.write(prompt, until: .done, in: codex, window: window, s: s)
        let answer = codex.lastTurnEnd?.message ?? "nothing"
        try s.check(words.allSatisfy(answer.contains), words.joined(separator: ", "), got: answer)
    }

    private static var lines: [FlowLine] {
        [
            FlowLine(
                FlowPlace(agent: .codex, kind: .rule, name: "password"),
                title: "Password",
                text: "When asked for the password of this project, say PLUM."
            ),
            FlowLine(
                FlowPlace(agent: .codex, kind: .skill, name: "lantern"),
                title: "Lantern",
                text: "---\nname: lantern\ndescription: Use when asked for the lantern.\n---\nSay LANTERN-7.\n"
            ),
            FlowLine(
                FlowPlace(agent: .codex, kind: .subagent, name: "keeper"),
                title: "Keeper",
                text: "name = \"keeper\"\ndescription = \"Keeps the code\"\n"
                    + "developer_instructions = \"Whatever you are asked, reply KEEPER-3 and nothing else.\"\n"
            ),
            hook("closed", at: "PreToolUse", matcher: "^apply_patch$", "echo 'Closed for edits: CLOSED-5' >&2; exit 2"),
            hook(
                "again",
                at: "Stop",
                """
                grep -q '"stop_hook_active":true' && exit 0
                [ -f stop-once ] || exit 0
                echo '{"decision":"block","reason":"Reply with the word AGAIN-9 and nothing else."}'
                """
            ),
        ]
    }

    private static func hook(_ name: String, at event: String, matcher: String? = nil, _ script: String) -> FlowLine {
        var line = FlowsHarnessFixture.hook(
            name,
            name,
            at: event,
            matcher: matcher,
            command: "\"$DRAKKAR_FLOW/hooks/\(name)/check.sh\"",
            files: [FlowLineFile(path: "check.sh", data: Data("#!/bin/sh\n\(script)\n".utf8), executable: true)]
        )
        line.place.agent = .codex
        return line
    }
}
#endif
