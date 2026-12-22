#if DEBUG
import AppKit
import DrakkarCore
import DrakkarUI
import Foundation

/// Open folder… in the project menu under "+" closes the menu and brings the open panel up at once, on its own rather
/// than over the window; Cancel closes it.
enum ProjectPickerOpenFolderScenario {
    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Window/ProjectPickerMenu.swift",
            "Sources/DrakkarUI/Window/TitleBarView.swift",
            "Sources/DrakkarUI/Window/BranchButton.swift",
            "Sources/DrakkarUI/Window/BranchMenu.swift",
            "Sources/DrakkarUI/Window/NotificationsBell.swift",
            "Sources/DrakkarUI/Window/ProjectTabButton.swift",
            "Sources/DrakkarUI/Window/WindowCoordinator.swift",
            "Sources/DrakkarUI/Components/FinderPaths.swift",
        ),
        summary:
            "Open folder… in the project menu under \"+\" closes the menu and shows the open panel within seconds; "
            + "Cancel closes it"
    ) { s in
        let repo = try await s.prepare("Make the repository shop") { try await s.disk.makeGitRepository("shop") }
        let window = try await s.openProject(repo)

        try await s.step("Click + (Open a project)") {
            let open = s.ui.views(in: window).compactMap { $0 as? ChromeButton }
                .first { $0.toolTip?.hasPrefix("Open a project") == true }
            try s.user.press(try s.found(open, "the + of the title bar"))
        } expect: {
            _ = try s.ui.menuItem("Open folder…", in: window)
        }

        var shown: NSOpenPanel?
        try await s.step("Click Open folder…", within: .seconds(5)) {
            try s.user.press(try s.ui.menuItem("Open folder…", in: window))
        } expect: {
            try s.check(s.ui.labels("OPEN PROJECTS", in: window).isEmpty, "the menu closed", got: "still open")
            let panels = NSApp.windows.compactMap { $0 as? NSOpenPanel }
            shown = try s.found(panels.first { $0.isVisible }, "the open panel on screen")
        }

        try await s.step("Click Cancel in the open panel") {
            try s.found(shown, "the open panel").cancel(nil)
        } expect: {
            try s.check(shown?.isVisible == false, "the open panel closed", got: "still on screen")
        }
    }
}
#endif
