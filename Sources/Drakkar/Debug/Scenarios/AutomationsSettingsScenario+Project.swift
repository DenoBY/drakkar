#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

extension AutomationsSettingsScenario {
    /// Project of General offers every project Drakkar knows, a closed one of a Welcome group among them, under No
    /// project: the filter narrows it whatever the case and ↵ picks the lit project and closes; with nothing found
    /// it reads No projects match, Esc empties the filter, and No project picked puts the automation back.
    static func projectFilter(_ s: ScenarioContext, settings: NSWindow) async throws {
        let automations = s.app.store.automations
        let repo = try await s.prepare("Make the repository atlas") {
            try await s.disk.makeGitRepository("atlas")
        }
        _ = try await s.openProject(repo)
        let path = try await s.prepare("atlas goes to the group Work on Welcome, its tab closes, Settings comes back") {
            let store = s.app.store
            let project = try s.ui.project(at: repo)
            let root = project.project.root
            _ = store.addGroup("Work", moving: root)
            store.closeProject(project)
            settings.orderFront(nil)
            store.isSettingsInFront = true
            // As the automation keeps it: without a `/` at its end.
            let path = root.path(percentEncoded: false)
            return path.hasSuffix("/") ? String(path.dropLast()) : path
        }
        func chosen() -> String? { automations.entry(slug: slug)?.automation?.projectPath }

        try await s.step("Click Project") {
            try s.user.press(try s.ui.accessibleButton("Project", in: settings))
        } expect: {
            let titles = s.ui.projectChoiceTitles(in: settings)
            try s.check(titles.first == "No project", "No project first", got: "\(titles)")
            try s.check(titles.contains("atlas"), "atlas, closed and in a group", got: "\(titles)")
            let none = try s.ui.menuItem("No project", in: settings)
            try s.check(none.isAccessibilitySelected(), "No project ticked", got: "not ticked")
        }
        try await s.step("Type ATL") {
            s.user.type("ATL", in: settings)
        } expect: {
            let titles = s.ui.projectChoiceTitles(in: settings)
            try ScenarioCheckFailure.requireEqual(titles, ["No project", "atlas"], "the rows")
        }
        await s.shot("project-filter", of: settings)
        try await s.step("Press ↵") {
            s.user.type("\n", in: settings)
        } expect: {
            try ScenarioCheckFailure.requireEqual(chosen(), path, "the automation's project")
            let titles = s.ui.projectChoiceTitles(in: settings)
            try s.check(titles.isEmpty, "the menu closed", got: "\(titles)")
            try ScenarioCheckFailure.requireEqual(
                try s.ui.accessibleButton("Project", in: settings).value,
                "atlas",
                "Project"
            )
        }
        try await s.step("Click Project") {
            try s.user.press(try s.ui.accessibleButton("Project", in: settings))
        } expect: {
            let atlas = try s.ui.menuItem("atlas", in: settings)
            try s.check(atlas.isAccessibilitySelected(), "atlas ticked", got: "not ticked")
        }
        try await s.step("Type zzz") {
            s.user.type("zzz", in: settings)
        } expect: {
            let titles = s.ui.projectChoiceTitles(in: settings)
            try ScenarioCheckFailure.requireEqual(titles, ["No project", "No projects match"], "the rows")
        }
        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: settings)
        } expect: {
            let titles = s.ui.projectChoiceTitles(in: settings)
            let emptied =
                titles.first == "No project" && titles.contains("atlas") && !titles.contains("No projects match")
            try s.check(emptied, "the filter emptied", got: "\(titles)")
            let atlas = try s.ui.menuItem("atlas", in: settings)
            try s.check(atlas.isAccessibilitySelected(), "atlas ticked", got: "not ticked")
        }
        try await s.step("Click No project") {
            try s.user.press(try s.ui.menuItem("No project", in: settings))
        } expect: {
            try s.check(chosen() == nil, "no project again", got: "\(chosen() ?? "")")
            let titles = s.ui.projectChoiceTitles(in: settings)
            try s.check(titles.isEmpty, "the menu closed", got: "\(titles)")
        }
    }
}
#endif
