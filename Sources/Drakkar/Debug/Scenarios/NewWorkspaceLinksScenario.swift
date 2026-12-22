#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarUI
import Foundation

/// The ways out of the New workspace form: "Workspace settings…" closes it and opens the project's
/// Workspace settings; "Edit types…" in the branch type menu closes it and opens Settings on Workspaces & Git,
/// where the branch types are.
enum NewWorkspaceLinksScenario {
    static let form = "New workspace"
    /// The line of the Workspace settings sheet while the settings are kept on this Mac.
    static let sheetLine = "Only you see these settings."

    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Dialogs/NewWorkspaceDialog.swift",
            "Sources/DrakkarState/Project/Creation/NewWorkspaceForm.swift",
            "Sources/DrakkarUI/Dialogs/NewWorkspaceFormLines.swift",
            "Sources/DrakkarState/Project/Creation/BranchCheck.swift",
            "Sources/DrakkarUI/Dialogs/NewWorkspaceParts.swift",
            "Sources/DrakkarUI/WorkspaceSettings/WorkspaceSettingsSheet.swift",
            "Sources/DrakkarUI/Settings/SettingsWindowController.swift",
            "Sources/DrakkarUI/Components/PopupMenu.swift",
            "Sources/DrakkarUI/Components/MenuItem.swift",
            "Sources/DrakkarUI/Components/MenuOutline.swift",
            "Sources/DrakkarUI/Components/MenuParts.swift",
            "Sources/DrakkarUI/Components/MenuRowView.swift",
            "Sources/DrakkarUI/Components/MenuSearchRow.swift",
            "Sources/DrakkarUI/Components/Dialog.swift",
        ),
        summary:
            "⇧⌘N: Workspace settings… in the form closes it and opens Workspace settings; Edit types… in the "
            + "type menu closes it and opens Settings on Workspaces & Git with Branch types"
    ) { s in
        let repo = try await s.prepare("Make the repository shop on main") {
            try await s.disk.makeRepository("shop")
        }
        let window = try await s.openProject(repo)
        try await s.prepare("Turn on the accessibility tree a screen reader would") {
            s.ui.exposeSwiftUIAccessibility()
        }

        try await s.step("Press ⇧⌘N (New Workspace with Options…)") {
            try s.user.press("N", .command, in: window)
        } expect: {
            _ = try s.ui.requireDialog(form, in: window)
        }

        try await s.step("Click Workspace settings… in the form") {
            let dialog = try s.ui.requireDialog(form, in: window)
            try s.user.press(try s.ui.button("Workspace settings…", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog(form, in: window) == nil, "the form closed", got: "still open")
            try s.check(s.ui.showsText("Workspace settings", in: window), "Workspace settings open", got: "closed")
            try s.check(s.ui.showsText(sheetLine, in: window), "“\(sheetLine)”", got: s.ui.buttonSummary(in: window))
        }
        await s.shot("workspace-settings", of: window)

        try await s.step("Click Done") {
            try s.user.press(try s.ui.accessibleButton("Done", in: window))
        } expect: {
            try s.check(!s.ui.showsText(sheetLine, in: window), "Workspace settings closed", got: "open")
        }

        try await s.step("Press ⇧⌘N again") {
            try s.user.press("N", .command, in: window)
        } expect: {
            _ = try s.ui.requireDialog(form, in: window)
        }

        try await s.step("Click the branch type select") {
            let dialog = try s.ui.requireDialog(form, in: window)
            try s.user.press(try typeSelect(in: dialog, s: s))
        } expect: {
            _ = try s.ui.menuItem("Edit types…", in: window)
        }
        await s.shot("type-menu", of: window)

        var settings: NSWindow?
        try await s.step("Click Edit types…") {
            try s.user.press(try s.ui.menuItem("Edit types…", in: window))
        } expect: {
            try s.check(s.ui.dialog(form, in: window) == nil, "the form closed", got: "still open")
            let opened = try s.ui.settingsWindow()
            try s.ui.requireSettingsPage("Workspaces & Git", in: opened)
            try s.check(s.ui.showsText("Branch types", in: opened), "Branch types on the page", got: "not there")
            settings = opened
        }
        let settingsWindow = try s.found(settings, "the Settings window")
        await s.shot("branch-types", of: settingsWindow)

        try await s.step("Press ⇧⌘W (Close Window)") {
            try s.user.press("W", .command, in: settingsWindow)
        } expect: {
            try s.check(!settingsWindow.isVisible, "the Settings window closed", got: "still open")
        }
    }

    /// The select of the branch type in the form, on the first type of the default list.
    private static func typeSelect(in dialog: NSView, s: ScenarioContext) throws -> NSView {
        let type = BranchName.defaultTypes[0]
        let selects = UIProbe.subtree(dialog).filter { $0.accessibilityRole() == .popUpButton }
        return try s.found(
            selects.first {
                $0.accessibilityLabel() == "Branch type" && ($0.accessibilityValue() as? String) == type
            },
            "the Branch type select reading “\(type)”",
            got: "selects: \(selects.map(describe).joined(separator: " | "))"
        )
    }

    /// A select as the failure shows it: `Branch type: feature`.
    private static func describe(_ select: NSView) -> String {
        "\(select.accessibilityLabel() ?? ""): \(select.accessibilityValue() ?? "")"
    }
}
#endif
