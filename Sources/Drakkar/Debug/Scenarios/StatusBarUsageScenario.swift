#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation
import IOKit.pwr_mgt

/// The focused claude's usage in the window's status bar, none for a shell; the limits at the sidebar's bottom; STATUS
/// BAR and SIDEBAR in Settings.
///
/// The model, effort and context of the claude of a workspace stand in the bar, the tokens in the tooltip; a
/// shell in focus has no usage, no name of the shell and no count of panes. In the smallest window the copy's path is
/// cut first, the context's share whole. The 5-hour and weekly limits stay at the bottom of the
/// sidebar, for a shell in focus too; one the agents no longer tell and the untick in Settings take their rows. The cup last in the right corner keeps the Mac's screen on until it is pressed
/// again, in the other modes too. Background tasks stand left of it: one is a bar alone, three a bar and `3 tasks`, the
/// user's Add to named first in the tooltip; the corner never gives way, in the smallest window too. Settings › Agents has no choice of the line under the prompt,
/// only STATUS BAR with the parts, Cost not ticked, and SIDEBAR with the limits.
enum StatusBarUsageScenario {
    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Sidebar/StatusBarUsage.swift",
            "Sources/DrakkarModel/Agents/UsageText.swift",
            "Sources/DrakkarModel/Agents/AgentUsage.swift",
            "Sources/DrakkarModel/Agents/LimitPace.swift",
            "Sources/DrakkarUI/Sidebar/SidebarLimitsView.swift",
            "Sources/DrakkarUI/Settings/SettingsStatusBar.swift",
            "Sources/DrakkarModel/Settings/StatusBarSettings.swift",
            "Sources/DrakkarUI/Sidebar/SidebarView.swift",
            "Sources/DrakkarUI/Components/ActivityCorner.swift",
            "Sources/DrakkarUI/Components/StatusBarCorner.swift",
            "Sources/DrakkarState/App/ScreenAwake.swift",
            "Sources/DrakkarModel/Power/SleepHold.swift",
            "Sources/DrakkarHostDarwin/PowerAssertionHold.swift",
            "Sources/DrakkarUI/Components/ActivityBar.swift",
        ),
        summary: "The focused claude's model and context in the status bar, none for a shell; folded in a narrow "
            + "window; the limits at the sidebar's bottom for any pane; Settings › Agents: STATUS BAR and SIDEBAR"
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
        try await s.step("Look at the status bar") {
        } expect: {
            try ScenarioCheckFailure.requireEqual(whole(), "Opus 5.5 (Concise) · high · 51% of 1M", "the usage")
            let label = try usageLabel(in: window, s: s)
            try ScenarioCheckFailure.requireEqual(label.stringValue, whole(), "the usage in the status bar")
            try ScenarioCheckFailure.requireEqual(
                label.toolTip,
                "Opus 5.5 (Concise) · 514.8K of 1M tokens · effort high",
                "the usage's tooltip"
            )
            try requireLast(try cup(in: window, s: s), in: try bar(in: window, s: s), s: s)
            try s.check(s.ui.labels("1 pane", in: window).isEmpty, "no count of panes", got: "1 pane")
            try requireLimits(["5-hour limit": "12% · 3h", "Weekly limit": "29% · 3d"], in: window, s: s)
        }
        await s.shot("agent-in-focus", of: window)
        try await requireDividerOnlyOverCutList(in: window, s: s)

        try await s.step("Click the cup at the right of the status bar") {
            try s.user.press(try cup(in: window, s: s))
        } expect: {
            try requireScreen(kept: true, s: s)
        }
        await s.shot("screen-kept-on", of: window)
        try await s.step("Press ⌘3 (Backlog)") {
            try s.user.press("3", .command, in: window)
        } expect: {
            try s.check(
                (try cup(in: window, s: s)).accessibilityValue() as? Bool == true,
                "the cup on in Backlog's bar",
                got: "off"
            )
        }
        try await s.step("Press ⌘1 (Workspaces) and click the cup again") {
            try s.user.press("1", .command, in: window)
            try s.user.press(try cup(in: window, s: s))
        } expect: {
            try requireScreen(kept: false, s: s)
        }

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
            try requireLast(corner, before: try cup(in: window, s: s), in: bar, s: s)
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
            try requireLast(corner, before: try cup(in: window, s: s), in: bar, s: s)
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
            try requireLimits(["5-hour limit": "12% · 3h", "Weekly limit": "29% · 3d"], in: window, s: s)
            let texts = UIProbe.subtree(try bar(in: window, s: s)).compactMap { ($0 as? NSTextField)?.stringValue }
            let shell = PaneView.shellName(s.app.store.settings.shell)
            try s.check(!texts.contains(shell), "no name of the shell", got: shell)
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
            try s.check(shown.contains("51%"), "51% in the usage", got: shown)
            // The copy's path is cut first; only then does the usage give way.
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
            try requireLast(corner, before: try cup(in: window, s: s), in: bar, s: s)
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
            try s.check(elements.contains { $0.name == "STATUS BAR" }, "the group STATUS BAR", got: "none")
            try s.check(!elements.contains { $0.name == "STATUS LINE" }, "no group STATUS LINE", got: "one")
            try s.check(elements.contains { $0.name == "SIDEBAR" }, "the group SIDEBAR", got: "none")
            for mode in ["Mine", "Off", "Drakkar"] {
                try s.check(s.ui.accessibleButtons(mode, in: settings).isEmpty, "no \(mode) mode", got: "one")
            }
            for (part, on) in [("Model", true), ("Context", true), ("Cost", false), ("5h / week limits", true)] {
                try ScenarioCheckFailure.requireEqual(try s.ui.accessibleSwitch(part, in: settings).isOn, on, part)
            }
        }
        await s.shot("settings-agents", of: settings)
        try await s.step("Untick 5h / week limits") {
            try s.user.press(try s.ui.accessibleSwitch("5h / week limits", in: settings))
        } expect: {
            try requireLimits([:], in: window, s: s)
        }
    }

    private static func requireDividerOnlyOverCutList(in window: NSWindow, s: ScenarioContext) async throws {
        func hasDivider() throws -> Bool {
            let limits = s.ui.views(in: window).compactMap { $0 as? SidebarLimitsView }.first
            return try s.found(limits, "the limits in the sidebar").isListCutAbove
        }
        try s.check(!(try hasDivider()), "no divider over the limits while the list fits", got: "a divider")
        let whole = window.frame
        let low = NSRect(x: whole.minX, y: whole.minY, width: whole.width, height: 300)
        try await s.step("Make the window too low for the list of workspaces") {
            window.setFrame(low, display: true)
        } expect: {
            try s.check(try hasDivider(), "a divider where the list is cut", got: "none")
        }
        await s.shot("list-cut", of: window)
        try await s.step("Make the window tall again") {
            window.setFrame(whole, display: true)
        } expect: {
            try s.check(!(try hasDivider()), "the divider gone", got: "still there")
        }
    }

    private static func requireLimits(
        _ expectedByCaption: [String: String],
        in window: NSWindow,
        s: ScenarioContext
    ) throws {
        let rows = s.ui.views(in: window).compactMap { $0 as? LimitRowView }
        let shown = Dictionary(
            uniqueKeysWithValues: rows.compactMap { row in
                row.pace.map { (row.iconColumn.toolTip ?? "", $0.summary) }
            }
        )
        try ScenarioCheckFailure.requireEqual(shown, expectedByCaption, "the limits in the sidebar")
        try s.check(
            rows.allSatisfy { row in row.superview.map { $0.bounds.contains(row.frame) } ?? false },
            "every limit whole in the block",
            got: rows.map { "\($0.frame)" }.joined(separator: ", ")
        )
    }

    /// The status bar of the project window.
    private static func bar(in window: NSWindow, s: ScenarioContext) throws -> StatusBarView {
        try s.found(s.ui.views(in: window).compactMap { $0 as? StatusBarView }.first, "the status bar")
    }

    /// The cup in the status bar on screen, whichever mode's it is.
    private static func cup(in window: NSWindow, s: ScenarioContext) throws -> NSView {
        try s.found(
            s.ui.views(in: window).first { $0.accessibilityIdentifier() == "keepScreenOn" },
            "the cup in the status bar"
        )
    }

    /// Fails unless macOS counts Drakkar's hold of the screen as `kept` says.
    private static func requireScreen(kept: Bool, s: ScenarioContext) throws {
        var all: Unmanaged<CFDictionary>?
        IOPMCopyAssertionsByProcess(&all)
        let byProcess = all?.takeRetainedValue() as? [NSNumber: [[String: Any]]] ?? [:]
        let own = byProcess[NSNumber(value: getpid())] ?? []
        let types = own.compactMap { $0[kIOPMAssertionTypeKey] as? String }
        let isKept = types.contains(kIOPMAssertPreventUserIdleDisplaySleep)
        try s.check(isKept == kept, kept ? "the screen kept on" : "the screen let go", got: "\(types)")
        try ScenarioCheckFailure.requireEqual(s.app.store.screenAwake.isOn, kept, "the switch")
    }

    /// Fails unless `corner` stands last in `bar`, or right before `cup`, every text of the bar left of it.
    private static func requireLast(
        _ corner: NSView,
        before cup: NSView? = nil,
        in bar: StatusBarView,
        s: ScenarioContext
    ) throws {
        let frame = bar.convert(corner.bounds, from: corner)
        let end = cup.map { bar.convert($0.bounds, from: $0).minX + Metrics.statusBarPadding } ?? bar.bounds.maxX
        try s.check(
            frame.maxX <= end && frame.maxX >= end - 2 * Metrics.statusBarPadding,
            "the corner at the right edge",
            got: "\(frame) before \(end)"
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
