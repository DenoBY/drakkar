import AppKit
import DrakkarCore
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// Synced lines of the copy list: the presets a project keeps out of git, a folder switched to synced,
/// a preset removed and added back from SUGGESTED, and a synced folder's edit carried back on Merge.
extension WorkspaceSettingsScenario {
    static let notes = "docs/notes.md"
    static let notesText = "# Notes\n- Ask before you migrate.\n"
    static let notesEdited = "# Notes\n- Migrate on a copy first.\n"

    /// A project that keeps `CLAUDE.md`, `.claude/` and `docs/` out of git: the presets show synced with
    /// the `claude` tag; `docs/`, added copied, is switched to synced, and Done keeps it so, on this Mac.
    static func syncedRows(project: ProjectStore, repo: URL, window: NSWindow, s: ScenarioContext) async throws {
        try await s.prepare("shop keeps CLAUDE.md, .claude/ and docs/ out of git, and has each") {
            try await s.disk.commit(
                "Ignore agent files and docs",
                writing: [".gitignore": "vendor/\nCLAUDE.md\n.claude/\ndocs/\n"],
                in: repo
            )
            try s.disk.write("# Shop\n", to: "CLAUDE.md", in: repo)
            try s.disk.write("Build it.\n", to: ".claude/skills/build/SKILL.md", in: repo)
            try s.disk.write(notesText, to: notes, in: repo)
        }
        try await s.prepare("Add docs/ with Add file or folder: the system's open panel is beyond a scenario") {
            let shown = project.workspaceSettings()
            let saved = project.saveWorkspaceSettings(
                setup: shown.setup,
                teardown: shown.teardown,
                copy: shown.copy + ["docs/"],
                shown: shown
            )
            try s.check(saved, "the copy list saved", got: "refused")
        }

        try await openSheet(window: window, s: s) {
            for preset in [".claude/", "CLAUDE.md"] {
                let row = try copyRow(preset, in: window, s: s)
                try ScenarioCheckFailure.requireEqual(row.tag, "claude", "the tag of \(preset)")
                try requireMode(.synced, of: row, preset)
            }
            try requireMode(.copied, of: try copyRow("docs/", in: window, s: s), "docs/")
        }

        try await s.step("Click synced on docs/") {
            try s.user.press(try copyRow("docs/", in: window, s: s).synced)
        } expect: {
            try requireMode(.synced, of: try copyRow("docs/", in: window, s: s), "docs/")
        }
        await s.shot("synced-rows", of: window)

        try await s.step("Click Done") {
            try s.user.press(try s.ui.accessibleButton("Done", in: window))
        } expect: {
            try s.check(!s.ui.showsText("Only you see these settings.", in: window), "the sheet closed", got: "open")
            let settings = project.workspaceSettings()
            try s.check(settings.sync.contains("docs"), "docs synced", got: settings.sync.joined(separator: ", "))
            try s.check(
                !settings.copy.contains("docs/"),
                "docs/ not copied",
                got: settings.copy.joined(separator: ", ")
            )
            let stored = try await storedPreferences(s)
            try s.check(
                stored.syncPaths?.contains("docs") == true,
                "docs in syncPaths of state.json",
                got: "\(stored.syncPaths ?? [])"
            )
            try s.check(
                stored.copyPaths?.contains("docs/") != true,
                "docs/ out of copyPaths of state.json",
                got: "\(stored.copyPaths ?? [])"
            )
        }

        try await openSheet(window: window, s: s) {
            try requireMode(.synced, of: try copyRow("docs/", in: window, s: s), "docs/")
            try requireMode(.synced, of: try copyRow("CLAUDE.md", in: window, s: s), "CLAUDE.md")
        }
    }

    /// With the sheet open: × on `CLAUDE.md` and Done remember it removed; Add file or folder then
    /// suggests it under SUGGESTED, and picking it makes it synced again.
    static func syncedPresets(window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Click × on CLAUDE.md") {
            try s.user.press(try copyRow("CLAUDE.md", in: window, s: s).remove)
        } expect: {
            try s.check(!s.ui.showsText("CLAUDE.md", in: window), "no CLAUDE.md row", got: "still there")
            _ = try copyRow(".claude/", in: window, s: s)
        }

        try await s.step("Click Done") {
            try s.user.press(try s.ui.accessibleButton("Done", in: window))
        } expect: {
            try s.check(!s.ui.showsText("Only you see these settings.", in: window), "the sheet closed", got: "open")
            let stored = try await storedPreferences(s)
            try ScenarioCheckFailure.requireEqual(stored.removedPresets, ["CLAUDE.md"], "removedPresets of state.json")
        }

        try await openSheet(window: window, s: s) {
            try s.check(!s.ui.showsText("CLAUDE.md", in: window), "no CLAUDE.md row", got: "back on its own")
            try requireMode(.synced, of: try copyRow(".claude/", in: window, s: s), ".claude/")
        }

        try await s.step("Click Add file or folder") {
            try s.user.press(try s.ui.accessibleButton("Add file or folder", in: window))
        } expect: {
            try s.check(window.attachedSheet == nil, "the menu, not the open panel", got: "the open panel")
            _ = try s.ui.label("SUGGESTED", in: window)
            _ = try s.ui.menuItem("CLAUDE.md", in: window)
            _ = try s.ui.menuItem("Choose file or folder…", in: window)
            try s.check((try? s.ui.menuItem(".claude/", in: window)) == nil, "no .claude/ suggested", got: "suggested")
        }
        await s.shot("suggested", of: window)

        try await s.step("Click CLAUDE.md") {
            try s.user.press(try s.ui.menuItem("CLAUDE.md", in: window))
        } expect: {
            try s.check((try? s.ui.menuItem("CLAUDE.md", in: window)) == nil, "the menu closed", got: "open")
            let row = try copyRow("CLAUDE.md", in: window, s: s)
            try ScenarioCheckFailure.requireEqual(row.tag, "claude", "the tag of CLAUDE.md")
            try requireMode(.synced, of: row, "CLAUDE.md")
        }

        try await s.step("Click Done") {
            try s.user.press(try s.ui.accessibleButton("Done", in: window))
        } expect: {
            try s.check(!s.ui.showsText("Only you see these settings.", in: window), "the sheet closed", got: "open")
            let stored = try await storedPreferences(s)
            try ScenarioCheckFailure.requireEqual(stored.removedPresets, [], "removedPresets of state.json")
        }
    }

    /// A new workspace gets its own `docs/`; claude edits a note there and commits its work; Merge
    /// carries the note back into main's `docs/` and says "Synced files updated: 1".
    static func syncedMerge(project: ProjectStore, repo: URL, window: NSWindow, s: ScenarioContext) async throws {
        let known = Set(project.workspaces.map(\.path))
        let question = "Run this setup?"
        // `.drakkar/serve.sh` came after the setup was allowed: the setup is asked about again.
        try await s.step("Press ⌘N (claude in a new workspace)", within: .seconds(30)) {
            try s.user.press("n", .command, in: window)
        } expect: {
            let dialog = try s.ui.requireDialog(question, in: window)
            _ = try s.ui.label("Changed since you approved: .drakkar/serve.sh", in: window, inside: dialog)
        }
        var workspace: WorkspaceModel?
        try await s.step("Click Run", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog(question, in: window)
            try s.user.press(try s.ui.button("Run", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog(question, in: window) == nil, "the question closed", got: "still open")
            let fresh = project.workspaces.first { !known.contains($0.path) && s.disk.exists($0.path) }
            let made = try s.found(fresh, "a new workspace", got: "none")
            try s.check(!project.isPreparing(made), "the workspace set up", got: "still preparing")
            try s.check(made.syncsAgentFiles, "its synced files", got: "not synced yet")
            try ScenarioCheckFailure.requireEqual(try s.disk.read(notes, in: made.path), notesText, "its \(notes)")
            workspace = made
        }
        let made = try s.found(workspace, "the new workspace")
        try await s.prepare("claude in \(made.name) edits \(notes) and commits its work") {
            try s.disk.write(notesEdited, to: notes, in: made.path)
            try await s.disk.commit("Add the cart", writing: ["cart.txt": "cart\n"], in: made.path)
        }

        try await s.step("Press ⌘3 (Review of the workspace)", within: .seconds(30)) {
            try s.user.press("3", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .review, "the mode")
            _ = try s.ui.label("SYNCED FILES", in: window)
            // On once Review has read the commit the workspace is ahead with.
            let merge = try s.ui.button("Merge into main…", in: window)
            try s.check(merge.isEnabled, "Merge into main… enabled", got: "disabled")
        }

        try await s.step("Click Merge into main…") {
            try s.user.press(try s.ui.button("Merge into main…", in: window))
        } expect: {
            _ = try s.ui.requireDialog("Merge into", in: window)
        }

        var sawNotice = false
        try await s.step("Click Merge", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Merge into", in: window)
            try s.user.press(try s.ui.button("Merge", in: window, inside: dialog))
        } expect: {
            if !s.ui.labels("Synced files updated: 1", in: window).isEmpty { sawNotice = true }
            try s.check(s.disk.exists(repo.appending(path: "cart.txt")), "the merge in main", got: "not merged")
            try ScenarioCheckFailure.requireEqual(try s.disk.read(notes, in: repo), notesEdited, "main's \(notes)")
            try s.check(sawNotice, "the notice “Synced files updated: 1”", got: "none yet")
        }
        await s.shot("synced-merged", of: window)
    }

    // MARK: - Helpers

    /// Opens Workspace settings from ▾ next to New workspace, then checks `sheet` on it.
    private static func openSheet(
        window: NSWindow,
        s: ScenarioContext,
        sheet: () async throws -> Void
    ) async throws {
        try await s.step("Click ▾ next to New workspace") {
            let more = s.ui.views(in: window).compactMap { $0 as? ChromeButton }.first {
                $0.toolTip == "Shell or options"
            }
            try s.user.press(try s.found(more, "the ▾ of New workspace"))
        } expect: {
            _ = try s.ui.menuItem("Workspace settings…", in: window)
        }
        try await s.step("Click Workspace settings…") {
            try s.user.press(try s.ui.menuItem("Workspace settings…", in: window))
        } expect: {
            try requireSheet("Only you see these settings.", in: window, s: s)
            try await sheet()
        }
    }

    /// A line of the copy list as the accessibility tree reads it: its tag and its three buttons.
    struct CopyRowControls {
        /// The text after the path, such as the `claude` of a preset.
        var tag: String?
        var copied: AccessibleElement
        var synced: AccessibleElement
        /// ×, which takes the line out.
        var remove: AccessibleElement
    }

    /// The line of the copy list whose path reads `title`: the buttons after it are `copied`, `synced`, ×.
    static func copyRow(_ title: String, in window: NSWindow, s: ScenarioContext) throws -> CopyRowControls {
        let elements = s.ui.accessibleElements(in: window)
        guard let index = elements.firstIndex(where: { $0.role == .staticText && $0.name == title }) else {
            throw ScenarioCheckFailure(expected: "a \(title) row", actual: s.ui.buttonSummary(in: window))
        }
        let after = elements[(index + 1)...]
        let buttons = Array(after.filter { $0.role == .button }.prefix(3))
        guard buttons.count == 3, buttons[0].reads("copied"), buttons[1].reads("synced") else {
            throw ScenarioCheckFailure(
                expected: "copied, synced and × after \(title)",
                actual: buttons.map(\.description).joined(separator: " | ")
            )
        }
        let tag = after.first.flatMap { $0.role == .staticText ? $0.name : nil }
        return CopyRowControls(tag: tag, copied: buttons[0], synced: buttons[1], remove: buttons[2])
    }

    /// Fails unless the segment `mode` of `row` is the chosen one.
    static func requireMode(_ mode: CopyMode, of row: CopyRowControls, _ title: String) throws {
        let chosen = [row.copied, row.synced].filter(\.isSelected).map(\.name)
        try ScenarioCheckFailure.requireEqual(chosen, [mode.rawValue], "the mode of \(title)")
    }

    /// The preferences of shop that `state.json` of the scenario's data folder holds.
    static func storedPreferences(_ s: ScenarioContext) async throws -> ProjectPreferences {
        let support = AppSupportFolder(url: s.root.url.appending(path: "support", directoryHint: .isDirectory))
        let state = try await FileAppStateStore(folder: support).load()
        let shop = state?.projectPreferences.first { $0.root.lastPathComponent == "shop" }
        return try s.found(shop, "shop's preferences in state.json")
    }
}
