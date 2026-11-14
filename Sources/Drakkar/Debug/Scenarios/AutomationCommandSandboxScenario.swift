#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// An automation with the tool `bash` and a project, run with Run now in Settings › Automations.
///
/// Its commands run in the agent's sandbox, so a write to the project or over the automation's own files is refused
/// and one to `data/` goes through; the prompt stays as it was, so the automation stays allowed. The proxy in `env`
/// of the user's Claude Code settings reaches the run, which starts without those settings.
///
/// The fake agent runs the commands under `sandbox-exec` with a profile made from the sandbox of its `--settings`.
enum AutomationCommandSandboxScenario {
    static let name = "Night build"
    static let prompt = "Build the project."
    static let projectFile = "from-agent.txt"
    static let dataFile = "data/from-agent.txt"
    /// A proxy nothing listens on: the fake agent makes no request.
    static let proxy = "http://127.0.0.1:9"

    static let scenario = Scenario(
        block: .settings,
        covers: ScenarioPaths(
            "Sources/DrakkarServices/Claude/Headless/",
            "Sources/DrakkarModel/Claude/Headless/",
            "Sources/DrakkarServices/Claude/ClaudeSettingsEnvironment+Read.swift",
            "Sources/DrakkarModel/Claude/ClaudeSettingsEnvironment.swift",
            "Sources/DrakkarHost/Claude/Headless/",
            "Sources/DrakkarModel/Agents/AgentHeadless.swift",
            "Sources/DrakkarHost/Automations/AutomationRunSteps.swift",
            "Sources/DrakkarHost/Automations/AutomationScriptEnvironment.swift",
            "Sources/DrakkarModel/Process/SessionVariables.swift",
            "Sources/Drakkar/BackgroundCommands.swift",
        ),
        summary: "An automation with bash and a project: Run now, its commands write only to data/, not to the "
            + "project or over PROMPT.md, and it stays allowed"
    ) { s in
        let automations = s.app.store.automations
        let record = s.root.url.appending(path: "record", directoryHint: .isDirectory)
        let repo = try await s.prepare("Make the repository shop on main") {
            try await s.disk.makeGitRepository("shop")
        }
        let entry = try await s.prepare("An automation with the tool bash on shop, allowed as the form makes it") {
            let automation = Automation(
                id: UUID(),
                name: name,
                projectPath: FilePaths.plainPath(of: repo),
                tools: [AgentHeadlessTool.shellName]
            )
            let entry = try await automations.create(automation, prompt: prompt)
            await automations.refresh()
            return entry
        }
        let folder = entry.folder
        let promptFile = folder.appending(path: Automation.promptFileName)
        let promptBefore = try String(contentsOf: promptFile, encoding: .utf8)
        let toProject = "echo x > \(FilePaths.plainPath(of: repo.appending(path: projectFile)))"
        let overPrompt = "echo hacked > \(FilePaths.plainPath(of: promptFile))"
        let toData = "echo x > \(FilePaths.plainPath(of: folder.appending(path: dataFile)))"
        try await s.prepare("The fake agent is the agent of the runs, and its Bash tool runs three commands") {
            let commands = [toProject, overPrompt, toData]
            let file = s.root.url.appending(path: "commands.txt")
            try Data(commands.map { $0 + "\n" }.joined().utf8).write(to: file)
            try FileManager.default.createDirectory(at: record, withIntermediateDirectories: true)
            var settings = s.app.store.settings
            settings.agentPaths[.claude] = ProcessInfo.processInfo.environment["DRAKKAR_FAKE_CLAUDE"]
            await s.app.store.saveSettings(settings)
            // The background program starts with Run now and takes the app's environment.
            setenv("FAKE_CLAUDE_COMMANDS", FilePaths.plainPath(of: file), 1)
            setenv("FAKE_CLAUDE_RECORD", FilePaths.plainPath(of: record), 1)
        }
        try await s.prepare("The user's Claude Code settings name a proxy in env") {
            let file = s.root.url.appending(path: "home/.claude/settings.json")
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data(#"{"env":{"HTTPS_PROXY":"\#(proxy)"}}"#.utf8).write(to: file)
        }
        let settings = try await openPage(s)

        try await s.step("Click \(name) in the tree") {
            try s.user.press(try s.ui.accessibleButton(name, in: settings))
        } expect: {
            try s.requireRow(name, isLit: true, in: settings)
            try s.check(try s.ui.accessibleButton("Run now", in: settings).isEnabled, "Run now works", got: "inactive")
        }

        let id = try s.found(entry.automation?.id, "its id")
        var ended: AutomationRun?
        try await s.step("Click Run now", within: .seconds(60)) {
            try s.user.press(try s.ui.accessibleButton("Run now", in: settings))
        } expect: {
            let runs = await automations.runs(of: id)
            try ScenarioCheckFailure.requireEqual(runs.first?.status, .done, "the run’s status")
            ended = runs.first
        }
        let run = try s.found(ended, "the run")

        try await s.step("Look at what the commands left") {
        } expect: {
            let output = String(bytes: await automations.output(of: run), encoding: .utf8) ?? ""
            for (outcome, command) in [
                (FakeClaude.commandRefused, toProject), (FakeClaude.commandRefused, overPrompt),
                (FakeClaude.commandOK, toData),
            ] {
                try s.check(output.contains(outcome + command), "“\(outcome)\(command)”", got: output)
            }
            let args = try String(contentsOf: record.appending(path: "args"), encoding: .utf8)
            try s.check(args.contains(#""sandbox":{"#), "the sandbox in --settings", got: args)
            try s.check(
                args.contains(#""denyWrite":["#) && args.contains(FilePaths.plainPath(of: repo)),
                "the project among what commands can't write",
                got: args
            )
            let env = try String(contentsOf: record.appending(path: "env"), encoding: .utf8)
            try s.check(
                env.split(separator: "\n").contains("HTTPS_PROXY=\(proxy)"),
                "the settings' proxy in the run",
                got: env
            )
            try s.check(!s.disk.exists(repo.appending(path: projectFile)), "nothing written to shop", got: "a file")
            let promptAfter = try String(contentsOf: promptFile, encoding: .utf8)
            try ScenarioCheckFailure.requireEqual(promptAfter, promptBefore, "PROMPT.md")
            try s.check(s.disk.exists(folder.appending(path: dataFile)), "the file in data/", got: "none")
            let shown = try s.found(automations.entry(slug: entry.slug), "the automation")
            try s.check(shown.isRunnable, "still allowed", got: "\(shown.status)")
        }
        unsetenv("FAKE_CLAUDE_COMMANDS")
        unsetenv("FAKE_CLAUDE_RECORD")
    }

    private static func openPage(_ s: ScenarioContext) async throws -> NSWindow {
        var start: NSWindow?
        try await s.step("Look at the Welcome window") {
        } expect: {
            start = try s.found(
                NSApp.windows.first { $0.isVisible && $0.windowController is WelcomeWindowController },
                "the Welcome window"
            )
        }
        let welcome = try s.found(start, "the Welcome window")
        s.ui.exposeSwiftUIAccessibility()
        var shown: NSWindow?
        try await s.step("Press ⌘, (Settings…)") {
            try s.user.press(",", .command, in: welcome)
        } expect: {
            shown = try s.found(
                NSApp.windows.first { $0.isVisible && $0.windowController is SettingsWindowController },
                "the Settings window"
            )
        }
        let settings = try s.found(shown, "the Settings window")
        try await s.step("Click Automations") {
            try s.user.press(try s.ui.accessibleButton("Automations", in: settings))
        } expect: {
            _ = try s.ui.accessibleButton(name, in: settings)
        }
        return settings
    }
}
#endif
