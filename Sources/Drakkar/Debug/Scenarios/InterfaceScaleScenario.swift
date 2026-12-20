#if DEBUG
import AppKit
import DrakkarCore
import DrakkarUI
import Foundation

/// Interface font size 15 draws the window larger: the Git log's branch tree rows are 28 tall, not 24.
///
/// The terminal keeps its own sizes: its padding stays 12 by 8 and its font the Terminal font size.
enum InterfaceScaleScenario {
    static let scenario = Scenario(
        block: .git,
        covers: ScenarioPaths(
            "Sources/DrakkarCore/Design/InterfaceScale.swift",
            "Sources/DrakkarCore/Design/DesignTokens+Generated.swift",
            "Sources/DrakkarTerminal/TerminalConfiguration.swift",
            "Sources/DrakkarTerminal/TerminalApp.swift",
            "Sources/DrakkarUI/Git/GitLogPanel.swift",
            "Sources/DrakkarUI/Git/GitLogMetrics.swift",
            "Sources/DrakkarUI/Git/BranchTree.swift",
        ),
        summary: "Interface font size 15 scales the window (branch tree rows 28), not the terminal's padding or font",
        interfaceFontSize: 15
    ) { s in
        let repo = try await s.prepare("Make shop") {
            try await s.disk.makeGitRepository("shop")
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)

        try await s.step("Look at what the terminal runs with") {
        } expect: {
            let lines = s.app.terminalApp.loadedConfig.components(separatedBy: "\n")
            let font = Settings().terminalFontSize
            let wanted = ["window-padding-x": "12", "window-padding-y": "8", "font-size": "\(font)"]
            let found = lines.filter { line in wanted.keys.contains { line.hasPrefix($0 + " = ") } }
            try ScenarioCheckFailure.requireEqual(
                found.sorted(),
                wanted.map { "\($0.key) = \($0.value)" }.sorted(),
                "the terminal's padding and font at their own sizes, not the interface's"
            )
        }

        try await s.step("Press ⌘9 (Git Log)") {
            try s.user.press("9", .command, in: window)
        } expect: {
            try s.check(project.viewState.isGitLogOpen, "the Git log open", got: "closed")
            let tree = try s.found(
                s.ui.views(in: window).lazy.compactMap { $0 as? BranchTree }.first,
                "the branch tree"
            )
            let heights = tree.subviews.filter(UIProbe.isOnScreen).map(\.frame.height)
            // The height at Interface font size 15: 24 at 13, scaled.
            try s.check(
                !heights.isEmpty && heights.allSatisfy { $0 == 28 },
                "the branch tree's rows 28 tall",
                got: heights.map { "\($0)" }.joined(separator: ", ")
            )
        }
        await s.shot("git-log", of: window)
    }
}
#endif
