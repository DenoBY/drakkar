import AppKit
import DrakkarCore
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// Settings › Flows: Allow a check that runs a command, move it into a set, Ungroup the set.
///
/// A set's lines live in `flows/<flow>/<set>/`, the others at the root of the flow's folder; the
/// approval is kept in `flow-approvals.json`, apart from the files, so moving a line between
/// folders neither allows nor withdraws it (skill `architecture`, `claude-code.md`, Flows).
enum FlowSetsScenario {
    static let slug = "strict"
    static let flowName = "Strict review"
    static let setName = "Review"
    static let setID = "review"
    static let check = "run-tests"
    static let checkTitle = "Run tests"
    static let rule = "keep-tidy"

    static let scenario = Scenario(
        block: .settings,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Settings/SettingsWindowController.swift",
            "Sources/DrakkarUI/Settings/SettingsModel.swift",
            "Sources/DrakkarUI/Settings/SettingsModel+FlowDialogs.swift",
            "Sources/DrakkarUI/Settings/SettingsFlowsPage.swift",
            "Sources/DrakkarUI/Settings/SettingsFlowSets.swift",
            "Sources/DrakkarUI/Settings/SettingsFlowLine.swift",
            "Sources/DrakkarUI/Settings/FlowsDialogs.swift",
            "Sources/DrakkarUI/Settings/SettingsPages.swift",
            "Sources/DrakkarUI/Settings/SettingsControls.swift",
            "Sources/DrakkarUI/Settings/SettingsMenu.swift",
            "Sources/DrakkarState/Flows/",
            "Sources/DrakkarUI/Welcome/",
        ),
        summary: "Settings › Flows: Allow a check, move it into the set Review, Ungroup; files move, the Allow stays"
    ) { s in
        let support = s.root.url.appending(path: "support", directoryHint: .isDirectory)
        let folder = support.appending(path: "flows/\(slug)", directoryHint: .isDirectory)
        try await s.prepare("Write the flow Strict review: the set Review with a rule, a check that runs swift test") {
            try writeFlow(in: folder)
        }
        let flows = s.app.store.flows
        var start: NSWindow?
        try await s.step("Look at the Welcome window") {
        } expect: {
            start = try s.found(
                NSApp.windows.first { $0.isVisible && $0.windowController is WelcomeWindowController },
                "the Welcome window"
            )
        }
        let welcome = try s.found(start, "the Welcome window")
        // The page is SwiftUI: its buttons are pressed through the accessibility tree, as VoiceOver does.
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

        try await s.step("Click Flows") {
            try s.user.press(try s.ui.accessibleButton("Flows", in: settings))
        } expect: {
            _ = try s.ui.accessibleButton(flowName, in: settings)
        }

        try await s.step("Click \(flowName) in the list of flows") {
            try s.user.press(try s.ui.accessibleButton(flowName, in: settings))
        } expect: {
            try s.check(s.ui.showsText("SETS", in: settings), "the group SETS", got: s.ui.buttonSummary(in: settings))
            _ = try s.ui.accessibleButton(setName, in: settings)
            try s.check(
                flows.isAwaitingApproval(check, in: slug),
                "\(checkTitle) waiting for Allow",
                got: "not waiting"
            )
            try s.check(
                s.ui.showsText("changed outside Drakkar · waiting for Allow", in: settings),
                "“changed outside Drakkar · waiting for Allow” under it",
                got: s.ui.buttonSummary(in: settings)
            )
        }
        await s.shot("waiting", of: settings)

        var allowed: String?
        try await s.step("Click Allow") {
            try s.user.press(try s.ui.accessibleButton("Allow", in: settings))
        } expect: {
            try s.check(!flows.isAwaitingApproval(check, in: slug), "\(checkTitle) allowed", got: "still waiting")
            try s.check(s.ui.accessibleButtons("Allow", in: settings).isEmpty, "no Allow left", got: "an Allow")
            allowed = try requireApproval(of: try line(check, flows: flows), support: support, s: s)
            try requireFile(folder.appending(path: "\(check).md"), s: s)
        }
        let approval = try s.found(allowed, "the approval key of \(checkTitle)")

        try await s.step("Click \(checkTitle) to open it") {
            try s.user.press(try s.ui.accessibleButton(checkTitle, in: settings))
        } expect: {
            let field = try s.ui.accessibleButton(after: "Set", in: settings)
            try s.check(field.reads("None"), "Set: None", got: field.description)
        }

        try await s.step("Click the Set field") {
            try s.user.press(try s.ui.accessibleButton(after: "Set", in: settings))
        } expect: {
            _ = try s.ui.accessibleButton("New set…", in: settings)
        }

        try await s.step("Choose \(setName)") {
            // The list holds None, the flow's sets and New set…; the set row above reads Review too.
            let choices = s.ui.accessibleButtons(setName, in: settings)
            try s.user.press(try s.found(choices.last, "\(setName) in the list"))
        } expect: {
            let moved = try line(check, flows: flows)
            try ScenarioCheckFailure.requireEqual(moved.set, setID, "the set of \(checkTitle)")
            try requireFile(folder.appending(path: "\(setID)/\(check).md"), s: s)
            try requireNoFile(folder.appending(path: "\(check).md"), s: s)
            try ScenarioCheckFailure.requireEqual(
                try requireApproval(of: moved, support: support, s: s),
                approval,
                "the approval of the moved line"
            )
            try s.check(!flows.isAwaitingApproval(check, in: slug), "\(checkTitle) still allowed", got: "waiting again")
            try s.check(
                !s.ui.showsText("changed outside Drakkar · waiting for Allow", in: settings),
                "nothing waiting for Allow on the page",
                got: "a line waiting"
            )
            // The line being edited stays in sight: its set shows its lines, the line is still open in it.
            try s.check(
                !s.ui.accessibleButtons("Collapse", in: settings).isEmpty
                    && s.ui.accessibleButtons("Expand", in: settings).isEmpty,
                "\(setName) expanded",
                got: "collapsed"
            )
            let field = try s.ui.accessibleButton(after: "Set", in: settings)
            try s.check(field.reads(setName), "the open line's Set: \(setName)", got: field.description)
            _ = try s.ui.accessibleButton("Done", in: settings)
        }

        try await s.step("Click Done") {
            try s.user.press(try s.ui.accessibleButton("Done", in: settings))
        } expect: {
            try s.check(s.ui.accessibleButtons("Delete", in: settings).isEmpty, "the line closed", got: "still open")
        }
        await s.shot("in-set", of: settings)

        try await s.step("Click the ⋯ of \(setName)") {
            try s.user.press(try s.ui.accessibleButton("More for \(setName)", in: settings))
        } expect: {
            _ = try s.ui.accessibleButton("Ungroup", in: settings)
        }

        try await s.step("Choose Ungroup") {
            try s.user.press(try s.ui.accessibleButton("Ungroup", in: settings))
        } expect: {
            let flow = try strictFlow(flows)
            try s.check(flow.sets.isEmpty, "no set left", got: flow.sets.map(\.name).joined(separator: ", "))
            for id in [check, rule] {
                let ungrouped = try line(id, flows: flows)
                try s.check(ungrouped.set == nil, "\(id) in no set", got: ungrouped.set ?? "")
                try requireFile(folder.appending(path: "\(id).md"), s: s)
            }
            try requireNoFile(folder.appending(path: setID, directoryHint: .isDirectory), s: s)
            let manifest = try String(contentsOf: folder.appending(path: "flow.json"), encoding: .utf8)
            try s.check(!manifest.contains("\"sets\""), "flow.json without sets", got: manifest)
            try ScenarioCheckFailure.requireEqual(
                try requireApproval(of: try line(check, flows: flows), support: support, s: s),
                approval,
                "the approval of the ungrouped line"
            )
            try s.check(!flows.isAwaitingApproval(check, in: slug), "\(checkTitle) still allowed", got: "waiting again")
            try s.check(!s.ui.showsText("SETS", in: settings), "the group SETS gone", got: "still there")
        }
        await s.shot("ungrouped", of: settings)
    }

    /// The flow on disk before Drakkar reads it: the set Review holding a rule in its folder, and a check
    /// that runs a command at the root, as a user writes them by hand.
    private static func writeFlow(in folder: URL) throws {
        try FileManager.default.createDirectory(
            at: folder.appending(path: setID, directoryHint: .isDirectory),
            withIntermediateDirectories: true
        )
        let manifest = """
            {"lines": ["\(rule)", "\(check)"], "name": "\(flowName)",
             "sets": [{"about": "Checks before claude says done", "enabled": true, "id": "\(setID)", "name": "\(setName)"}]}

            """
        let ruleFile = """
            ---
            kind: rule
            title: Keep tidy
            enabled: true
            set: \(setID)
            ---

            Remove what you no longer use.

            """
        let checkFile = """
            ---
            kind: tool-check
            title: \(checkTitle)
            enabled: true
            about: Runs the tests after edits
            timing: after
            tools: Edit, Write
            action: command
            ---

            swift test

            """
        try Data(manifest.utf8).write(to: folder.appending(path: FlowFile.manifestName))
        try Data(ruleFile.utf8).write(to: folder.appending(path: "\(setID)/\(rule).md"))
        try Data(checkFile.utf8).write(to: folder.appending(path: "\(check).md"))
    }

    private static func strictFlow(_ flows: FlowsStore) throws(ScenarioCheckFailure) -> Flow {
        guard let flow = flows.flows.first(where: { $0.slug == slug }) else {
            throw ScenarioCheckFailure(
                expected: "the flow \(slug)",
                actual: "flows: \(flows.flows.map(\.slug).joined(separator: ", "))"
            )
        }
        return flow
    }

    private static func line(_ id: String, flows: FlowsStore) throws(ScenarioCheckFailure) -> FlowLine {
        let flow = try strictFlow(flows)
        guard let line = flow.line(id) else {
            throw ScenarioCheckFailure(
                expected: "the line \(id)",
                actual: "lines: \(flow.lines.map(\.id).joined(separator: ", "))"
            )
        }
        return line
    }

    /// The approval key of `line`, once `flow-approvals.json` on disk holds it.
    private static func requireApproval(of line: FlowLine, support: URL, s: ScenarioContext) throws -> String {
        let key = try s.found(FlowApprovals.key(for: line, inFlow: slug), "an approval key for \(line.id)")
        let approvals = FlowApprovals.read(folder: AppSupportFolder(url: support))
        try s.check(
            approvals.keys.contains(key),
            "\(FlowApprovals.fileName) to hold the approval of \(line.id)",
            got: "\(approvals.keys.count) other approvals"
        )
        return key
    }

    private static func requireFile(_ url: URL, s: ScenarioContext) throws {
        try s.check(s.disk.exists(url), "\(relative(url)) on disk", got: "no such file")
    }

    private static func requireNoFile(_ url: URL, s: ScenarioContext) throws {
        try s.check(!s.disk.exists(url), "no \(relative(url))", got: "it is still there")
    }

    /// `url` from `flows/` on, for a failure message.
    private static func relative(_ url: URL) -> String {
        let path = url.path(percentEncoded: false)
        guard let range = path.range(of: "/flows/") else { return path }
        return "flows/" + path[range.upperBound...]
    }
}
