#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// The focused claude's usage in the window's status bar, none for a shell; Mine | Off and STATUS BAR in Settings.
///
/// The model, effort, context and limits of the claude of a workspace stand before the shell, the tokens in the
/// tooltip; a shell in focus leaves the bar as it was, with no count of panes. In the smallest window the copy's path
/// is cut first and the shell gives way before the usage folds, its shares whole. Background tasks stand last in the
/// right corner: one is a bar alone, three a bar and `3 tasks`, the user's Add to named first in the tooltip; the
/// corner never gives way, in the smallest window too. Settings › Agents offers Mine | Off for the line under
/// the prompt, Off by default, and STATUS BAR the parts, Cost not ticked.
enum StatusBarUsageScenario {
    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Sidebar/StatusBarUsage.swift",
            "Sources/DrakkarModel/Agents/UsageText.swift",
            "Sources/DrakkarModel/Agents/AgentUsage.swift",
            "Sources/DrakkarUI/Settings/SettingsStatusLine.swift",
            "Sources/DrakkarCore/Settings/Settings+StatusLine.swift",
            "Sources/DrakkarUI/Sidebar/SidebarView.swift",
            "Sources/DrakkarUI/Components/ActivityCorner.swift",
            "Sources/DrakkarUI/Components/ActivityBar.swift",
        ),
        summary: "The focused claude's model and limits in the status bar, none for a shell; folded in a narrow "
            + "window with the shares whole; Settings › Agents: Mine | Off, STATUS BAR parts"
    ) { s in
        let repo = try await s.prepare("Make shop") {
            try await s.disk.makeGitRepository("shop")
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)

        let question = "Set up workspaces for shop?"
        try await s.step("Press ⌘N (claude in a new workspace)") {
            try s.user.press("n", .command, in: window)
        } expect: {
            _ = try s.ui.requireDialog(question, in: window)
        }
        var claude: PaneModel?
        try await s.step("Click Nothing to set up", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog(question, in: window)
            try s.user.press(try s.ui.button("Nothing to set up", in: window, inside: dialog))
        } expect: {
            try s.check(!project.workspaces.isEmpty, "a workspace", got: "none")
            claude = try s.runningClaude(in: project)
        }
        let pane = try s.found(claude, "the claude pane")
        let usage = AgentUsage(
            model: "Opus 5.5",
            outputStyle: "concise",
            effort: "high",
            context: .init(usedTokens: 514_800, windowSize: 1_000_000, percent: 51),
            fiveHour: .init(percent: 12, resetsAt: Date().addingTimeInterval(3 * 3600)),
            week: .init(percent: 29, resetsAt: Date().addingTimeInterval(3 * 24 * 3600))
        )
        try await s.prepare("That claude reports its model, effort, context and limits") {
            s.app.store.playUsage(usage, ofAgent: pane.agentID)
        }
        func whole() -> String {
            UsageText.pieces(usage, parts: StatusBarParts()).map(\.text).joined()
        }
        let shell = PaneView.shellName(s.app.store.settings.shell)
        try await s.step("Look at the status bar") {
        } expect: {
            let start = "Opus 5.5 (Concise) · high · 51% of 1M · 5h 12% → "
            try s.check(whole().hasPrefix(start), "the usage", got: whole())
            let label = try usageLabel(in: window, s: s)
            try ScenarioCheckFailure.requireEqual(label.stringValue, whole(), "the usage in the status bar")
            try ScenarioCheckFailure.requireEqual(
                label.toolTip,
                "Opus 5.5 (Concise) · 514.8K of 1M tokens · effort high",
                "the usage's tooltip"
            )
            let shellLabel = try s.ui.label(shell, in: window, inside: try bar(in: window, s: s))
            try s.check(label.frame.maxX <= shellLabel.frame.minX, "the usage before \(shell)", got: "\(label.frame)")
            try s.check(s.ui.labels("1 pane", in: window).isEmpty, "no count of panes", got: "1 pane")
        }
        await s.shot("agent-in-focus", of: window)

        var tasks: [ActivityHandle] = []
        try await s.prepare("A sync of docs/ to HardBox runs in the background") {
            tasks.append(
                s.app.store.activities.begin(
                    "Syncing docs/ to HardBox",
                    on: .server("HardBox"),
                    place: "shop",
                    detail: "4 files changed on this Mac",
                    by: .automatic,
                    afterQuit: .catchesUpOnLaunch
                )
            )
        }
        try await s.step("Look at the right corner of the status bar") {
        } expect: {
            let bar = try bar(in: window, s: s)
            let corner = try s.ui.activityCorner(in: window)
            try ScenarioCheckFailure.requireEqual(corner.toolTip, "Syncing docs/ to HardBox", "the corner's tooltip")
            try s.check(s.ui.labels("1 tasks", in: window).isEmpty, "a bar alone for one task", got: "a count")
            try requireLast(corner, in: bar, s: s)
        }
        try await s.prepare("Add to HardBox at 42% and an update of dev-1's host run too") {
            tasks.append(
                s.app.store.activities.begin(
                    "Adding shop to HardBox",
                    on: .server("HardBox"),
                    place: "shop",
                    detail: "129 of 212 MB · 8.3 MB/s",
                    progress: .share(0.42),
                    by: .user,
                    afterQuit: .startsOver
                )
            )
            tasks.append(
                s.app.store.activities.begin(
                    "Updating Drakkar on dev-1",
                    on: .server("dev-1"),
                    detail: "0.41.2 → 0.42.0 · agents keep running",
                    by: .automatic,
                    afterQuit: .resumesOnLaunch
                )
            )
        }
        try await s.step("Look at the right corner of the status bar again") {
        } expect: {
            let bar = try bar(in: window, s: s)
            let corner = try s.ui.activityCorner(in: window)
            _ = try s.ui.label("3 tasks", in: window, inside: corner)
            try ScenarioCheckFailure.requireEqual(
                corner.toolTip,
                "Adding shop to HardBox · 42%\n+2 more",
                "the corner's tooltip"
            )
            try requireLast(corner, in: bar, s: s)
            try ScenarioCheckFailure.requireEqual(
                try usageLabel(in: window, s: s).stringValue,
                whole(),
                "the usage whole beside the corner"
            )
        }
        await s.shot("tasks-corner", of: window)

        try await s.step("Choose File › New Shell Tab") {
            try s.user.choose("File", "New Shell Tab", in: window)
        } expect: {
            try s.check(project.activeTab?.primaryKind == .shell, "a shell tab in front", got: "another tab")
            try s.check((try? usageLabel(in: window, s: s)) == nil, "no usage for a shell", got: "the usage")
            _ = try s.ui.label(shell, in: window, inside: try bar(in: window, s: s))
        }
        try await s.step("Press ⇧⌘[ (Previous Tab)") {
            try s.user.press("{", .command, in: window)
        } expect: {
            let label = try usageLabel(in: window, s: s)
            try ScenarioCheckFailure.requireEqual(label.stringValue, whole(), "the usage back with claude in front")
        }

        try await s.useSmallestWindow(window)
        try await s.step("Look at the status bar of the smallest window") {
        } expect: {
            let bar = try bar(in: window, s: s)
            let label = try usageLabel(in: window, s: s)
            let shown = label.stringValue
            for share in ["51%", "5h 12%", "week 29%"] {
                try s.check(shown.contains(share), "\(share) in the usage", got: shown)
            }
            // The copy's path is cut first; only then do the shell and the usage give way.
            let path = try s.found(
                UIProbe.subtree(bar).compactMap { $0 as? NSTextField }.first {
                    !$0.isHidden && $0.stringValue.hasSuffix("ws-1")
                },
                "the copy's path in the status bar"
            )
            try s.check(
                path.stringValue.contains("…") || path.stringValue == "ws-1",
                "the path cut",
                got: path.stringValue
            )
            if shown != whole() {
                try s.check(
                    !s.ui.labels(shell, in: window).contains { $0.isDescendant(of: bar) },
                    "\(shell) given way before the usage folds",
                    got: "\(shell) beside “\(shown)”"
                )
            }
            try s.check(
                label.frame.width >= label.fittingWidth - 0.5 && label.frame.maxX <= bar.bounds.maxX,
                "the usage whole in the bar",
                got: "\(label.frame) of \(label.fittingWidth) in \(bar.bounds)"
            )
            let left = UIProbe.subtree(bar).compactMap { $0 as? NSTextField }
                .filter { !$0.isHidden && $0 !== label && $0.frame.maxX <= label.frame.midX }
            try s.check(
                left.allSatisfy { $0.frame.maxX <= label.frame.minX },
                "nothing under the usage",
                got: left.map { "\($0.stringValue) \($0.frame)" }.joined(separator: ", ")
            )
            // The corner keeps its place: the bar and the count whole, after the usage.
            let corner = try s.ui.activityCorner(in: window)
            let count = try s.ui.label("3 tasks", in: window, inside: corner)
            try s.check(
                count.frame.width >= count.fittingSize.width - 0.5,
                "3 tasks whole",
                got: "\(count.frame.width) of \(count.fittingSize.width)"
            )
            try requireLast(corner, in: bar, s: s)
        }
        await s.shot("smallest-window", of: window)

        try await s.prepare("The three tasks end") {
            for task in tasks { task.end() }
        }
        try await s.step("Look at the right corner of the status bar once they ended") {
        } expect: {
            try s.check(s.ui.hasNoActivityCorner(in: window), "no corner without tasks", got: "the corner")
            let label = try usageLabel(in: window, s: s)
            try ScenarioCheckFailure.requireEqual(label.stringValue, whole(), "the usage back whole")
        }

        var shown: NSWindow?
        try await s.step("Press ⌘, (Settings…) and click Agents") {
            try s.user.press(",", .command, in: window)
        } expect: {
            let settings = try s.ui.settingsWindow()
            s.ui.exposeSwiftUIAccessibility()
            shown = settings
        }
        let settings = try s.found(shown, "the Settings window")
        try await s.step("Click Agents") {
            try s.user.press(try s.ui.accessibleButton("Agents", in: settings))
        } expect: {
            try s.ui.requireSettingsPage("Agents", in: settings)
            let elements = s.ui.accessibleElements(in: settings)
            for heading in ["STATUS LINE", "STATUS BAR"] {
                try s.check(elements.contains { $0.name == heading }, "the group \(heading)", got: "none")
            }
            try s.check(s.ui.accessibleButtons("Drakkar", in: settings).isEmpty, "no Drakkar mode", got: "one")
            _ = try s.ui.accessibleButton("Mine", in: settings)
            let off = try s.ui.accessibleButton("Off", in: settings)
            try s.check(off.isSelected, "Off chosen by default", got: "not chosen")
            for (part, on) in [("Model", true), ("Context", true), ("Cost", false)] {
                try ScenarioCheckFailure.requireEqual(try s.ui.accessibleSwitch(part, in: settings).isOn, on, part)
            }
        }
        await s.shot("settings-agents", of: settings)
    }

    /// The status bar of the project window.
    private static func bar(in window: NSWindow, s: ScenarioContext) throws -> StatusBarView {
        try s.found(s.ui.views(in: window).compactMap { $0 as? StatusBarView }.first, "the status bar")
    }

    /// Fails unless `corner` stands last in `bar`, inside its right padding, every text of the bar left of it.
    private static func requireLast(_ corner: NSView, in bar: StatusBarView, s: ScenarioContext) throws {
        let frame = bar.convert(corner.bounds, from: corner)
        try s.check(
            frame.maxX <= bar.bounds.maxX && frame.maxX >= bar.bounds.maxX - Metrics.statusBarPadding,
            "the corner at the right edge",
            got: "\(frame) in \(bar.bounds)"
        )
        let texts = UIProbe.subtree(bar).compactMap { $0 as? NSTextField }
            .filter { !$0.isHidden && !$0.stringValue.isEmpty && !$0.isDescendant(of: corner) }
        try s.check(
            texts.allSatisfy { bar.convert($0.bounds, from: $0).maxX <= frame.minX },
            "every other item left of the corner",
            got: texts.map { "\($0.stringValue) \(bar.convert($0.bounds, from: $0))" }.joined(separator: ", ")
        )
    }

    /// The label of the usage in the status bar, shown.
    private static func usageLabel(in window: NSWindow, s: ScenarioContext) throws -> TextLabel {
        let bar = try bar(in: window, s: s)
        let labels = UIProbe.subtree(bar).compactMap { $0 as? TextLabel }
        return try s.found(
            labels.first { !$0.isHidden && $0.stringValue.contains("51%") },
            "the usage in the status bar"
        )
    }
}
#endif
