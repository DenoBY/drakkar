#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

extension ConnectionsSettingsScenario {
    /// BOUND TO under Change offers every project Drakkar knows, a closed one of a Welcome group among them: the filter
    /// narrows it whatever the case, ↵ ticks the lit project and the menu stays, Esc empties the filter and a second
    /// Esc closes the menu.
    ///
    /// All projects over them ticks every project; unticked, atlas alone is back.
    static func boundToFilter(_ s: ScenarioContext, settings: NSWindow, connections: ConnectionsStore) async throws {
        let repo = try await s.prepare("Make the repository atlas") {
            try await s.disk.makeGitRepository("atlas")
        }
        _ = try await s.openProject(repo)
        let path = try await s.prepare("atlas goes to the group Work on Welcome, its tab closes, Settings comes back") {
            let store = s.app.store
            let project = try s.ui.project(at: repo)
            let root = project.project.root
            _ = store.knownProjects.addGroup("Work", moving: root)
            store.appWindows.closeProject(project)
            settings.orderFront(nil)
            store.appWindows.isSettingsInFront = true
            return try s.found(ConnectionReach.key(root.path(percentEncoded: false)), "its path")
        }
        let open = try s.found(s.app.store.appWindows.projects.first?.project.name, "a project open")

        try await s.step("Click the folder empty") {
            try s.user.press(try folderRow("empty", s, in: settings))
        } expect: {
            try s.check(s.ui.showsText("Holds", in: settings), "the folder's panel", got: "not shown")
            _ = try s.ui.accessibleButton("Change Bound to", in: settings)
        }
        try await s.step("Click Change at Bound to") {
            try s.user.press(try s.ui.accessibleButton("Change Bound to", in: settings))
        } expect: {
            try s.check(s.ui.showsText("BOUND TO", in: settings), "the Bound to heading", got: "not shown")
            let titles = s.ui.projectChoiceTitles(in: settings)
            let top = [ConnectionsStore.allProjectsName, open]
            try s.check(Array(titles.prefix(2)) == top, "All projects, then the open \(open)", got: "\(titles)")
            try s.check(titles.contains("atlas"), "atlas, closed and in a group", got: "\(titles)")
            let scratch = ConnectionsStore.scratchName
            try s.check(!titles.contains(scratch), "no \(scratch): it gets every connection", got: "\(titles)")
            let atlas = try s.ui.menuItem("atlas", in: settings)
            try s.check(!atlas.isAccessibilitySelected(), "atlas not ticked", got: "ticked")
        }
        try await s.step("Type TLA") {
            s.user.type("TLA", in: settings)
        } expect: {
            let titles = s.ui.projectChoiceTitles(in: settings)
            try ScenarioCheckFailure.requireEqual(titles, [ConnectionsStore.allProjectsName, "atlas"], "the rows")
        }
        await s.shot("bound-to-filter", of: settings)
        try await s.step("Press ↵") {
            s.user.type("\n", in: settings)
        } expect: {
            let bound = connections.snapshot.bindings.folder("empty").projects
            try s.check(bound.contains(path), "empty bound to atlas", got: "\(bound)")
            let atlas = try s.ui.menuItem("atlas", in: settings)
            try s.check(atlas.isAccessibilitySelected(), "atlas ticked, the menu open", got: "not ticked")
        }
        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: settings)
        } expect: {
            let titles = s.ui.projectChoiceTitles(in: settings)
            try s.check(titles.contains(open), "the filter emptied, \(open) back", got: "\(titles)")
        }
        let allProjects = ConnectionsStore.allProjectsName
        try await s.step("Click All projects") {
            try s.user.press(try s.ui.menuItem(allProjects, in: settings))
        } expect: {
            let bound = connections.snapshot.bindings.folder("empty")
            try s.check(bound.allProjects, "empty bound to all projects", got: "\(bound)")
            for title in [allProjects, open, "atlas"] {
                let row = try s.ui.menuItem(title, in: settings)
                try s.check(row.isAccessibilitySelected(), "\(title) ticked", got: "not ticked")
            }
        }
        await s.shot("bound-to-all", of: settings)
        try await s.step("Click All projects again") {
            try s.user.press(try s.ui.menuItem(allProjects, in: settings))
        } expect: {
            let bound = connections.snapshot.bindings.folder("empty")
            let isOnlyAtlas = !bound.allProjects && bound.projects == [path]
            try s.check(isOnlyAtlas, "empty bound to atlas alone again", got: "\(bound)")
        }
        try await s.step("Press Esc again") {
            s.user.pressInFocus("\u{1b}", [], in: settings)
        } expect: {
            let titles = s.ui.projectChoiceTitles(in: settings)
            try s.check(titles.isEmpty, "the menu closed", got: "\(titles)")
        }
    }
}
#endif
