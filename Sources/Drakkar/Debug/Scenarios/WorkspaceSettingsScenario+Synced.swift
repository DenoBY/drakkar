#if DEBUG
import AppKit
import DrakkarCore
import DrakkarHost
import DrakkarModel
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// Synced lines of the copy list: the presets a project keeps out of git, a folder switched to synced,
/// a preset removed and added back from SUGGESTED, a synced folder's edit carried back on Merge, and lines git
/// sees with Ignore on this Mac, synced and copied.
extension WorkspaceSettingsScenario {
    static let notes = "docs/notes.md"
    static let notesText = "# Notes\n- Ask before you migrate.\n"
    static let notesEdited = "# Notes\n- Migrate on a copy first.\n"

    /// A project that keeps its agent files and `docs/` out of git: the presets show synced with
    /// the tags of who reads them; `docs/`, added copied, is switched to synced, and Done keeps it so, on this Mac.
    static func syncedRows(project: ProjectStore, repo: URL, window: NSWindow, s: ScenarioContext) async throws {
        try await s.prepare("shop keeps CLAUDE.md, .claude/, AGENTS.md, .codex/ and docs/ out of git, and has each") {
            try await s.disk.commit(
                "Ignore agent files and docs",
                writing: [".gitignore": "vendor/\nCLAUDE.md\n.claude/\nAGENTS.md\n.codex/\ndocs/\n"],
                in: repo
            )
            try s.disk.write("# Shop\n", to: "CLAUDE.md", in: repo)
            try s.disk.write("Build it.\n", to: ".claude/skills/build/SKILL.md", in: repo)
            try s.disk.write("# Shop\n", to: "AGENTS.md", in: repo)
            try s.disk.write("model = \"gpt-6-luna\"\n", to: ".codex/config.toml", in: repo)
            try s.disk.write(notesText, to: notes, in: repo)
        }
        try await s.prepare("Add docs/ with Add file or folder: the system's open panel is beyond a scenario") {
            let shown = project.settings.snapshot()
            let saved = project.settings.saveWorkspaceSettings(
                setup: shown.setup,
                teardown: shown.teardown,
                copy: shown.copy + ["docs/"],
                shown: shown
            )
            try s.check(saved, "the copy list saved", got: "refused")
        }

        try await openSheet(window: window, s: s) {
            let presets = [
                ".claude/": "Claude", "CLAUDE.md": "Claude", "AGENTS.md": "Claude, Codex", ".codex/": "Codex",
            ]
            for (preset, tag) in presets {
                let row = try copyRow(preset, in: window, s: s)
                try ScenarioCheckFailure.requireEqual(row.tag, tag, "the tag of \(preset)")
                try requireMode(.sync, of: row, preset)
            }
            try s.check(
                (try? copyRow(".agents/", in: window, s: s)) == nil,
                "no row for .agents/, which shop has not",
                got: "a row"
            )
            try requireMode(.copy, of: try copyRow("docs/", in: window, s: s), "docs/")
        }

        try await s.step("Click sync on docs/") {
            try s.user.press(try copyRow("docs/", in: window, s: s).sync)
        } expect: {
            try requireMode(.sync, of: try copyRow("docs/", in: window, s: s), "docs/")
        }
        await s.shot("synced-rows", of: window)

        try await s.step("Click Done") {
            try s.user.press(try s.ui.accessibleButton("Done", in: window))
        } expect: {
            try s.check(!s.ui.showsText("Only you see these settings.", in: window), "the sheet closed", got: "open")
            let settings = project.settings.snapshot()
            try s.check(settings.sync.contains("docs"), "docs synced", got: settings.sync.joined(separator: ", "))
            try s.check(
                !settings.copy.contains("docs/"),
                "docs/ not copied",
                got: settings.copy.joined(separator: ", ")
            )
            let stored = try await storedPreferences(s)
            try s.check(
                stored.syncPaths?.contains("docs") == true,
                "docs in syncPaths of project-preferences.json",
                got: "\(stored.syncPaths ?? [])"
            )
            try s.check(
                stored.copyPaths?.contains("docs/") != true,
                "docs/ out of copyPaths of project-preferences.json",
                got: "\(stored.copyPaths ?? [])"
            )
        }

        try await openSheet(window: window, s: s) {
            try requireMode(.sync, of: try copyRow("docs/", in: window, s: s), "docs/")
            try requireMode(.sync, of: try copyRow("CLAUDE.md", in: window, s: s), "CLAUDE.md")
        }
    }

    /// With the sheet open: × on `CLAUDE.md` and Done remember it removed; Choose file or folder… of Add file or folder
    /// opens the open panel in the project; Add file or folder then suggests `CLAUDE.md` under SUGGESTED, and picking it
    /// makes it synced again.
    static func syncedPresets(repo: URL, window: NSWindow, s: ScenarioContext) async throws {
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
            try ScenarioCheckFailure.requireEqual(
                stored.removedPresets,
                ["CLAUDE.md"],
                "removedPresets of project-preferences.json"
            )
        }

        try await openSheet(window: window, s: s) {
            try s.check(!s.ui.showsText("CLAUDE.md", in: window), "no CLAUDE.md row", got: "back on its own")
            try requireMode(.sync, of: try copyRow(".claude/", in: window, s: s), ".claude/")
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

        try await OpenPanelProbe.open("Click Choose file or folder…", showing: repo, over: window, s: s) {
            try s.user.press(try s.ui.menuItem("Choose file or folder…", in: window))
        }

        try await s.step("Click Add file or folder again") {
            try s.user.press(try s.ui.accessibleButton("Add file or folder", in: window))
        } expect: {
            _ = try s.ui.menuItem("CLAUDE.md", in: window)
        }

        try await s.step("Click CLAUDE.md") {
            try s.user.press(try s.ui.menuItem("CLAUDE.md", in: window))
        } expect: {
            try s.check((try? s.ui.menuItem("CLAUDE.md", in: window)) == nil, "the menu closed", got: "open")
            let row = try copyRow("CLAUDE.md", in: window, s: s)
            try ScenarioCheckFailure.requireEqual(row.tag, "Claude", "the tag of CLAUDE.md")
            try requireMode(.sync, of: row, "CLAUDE.md")
        }

        try await s.step("Click Done") {
            try s.user.press(try s.ui.accessibleButton("Done", in: window))
        } expect: {
            try s.check(!s.ui.showsText("Only you see these settings.", in: window), "the sheet closed", got: "open")
            let stored = try await storedPreferences(s)
            try ScenarioCheckFailure.requireEqual(
                stored.removedPresets,
                [],
                "removedPresets of project-preferences.json"
            )
        }
    }

    /// A new workspace gets its own `docs/`; claude edits a note there and commits its work; Merge
    /// carries the note back into main's `docs/`, and the merged notice says "synced files updated: 1".
    static func syncedMerge(project: ProjectStore, repo: URL, window: NSWindow, s: ScenarioContext) async throws {
        let known = Set(project.workspaces.map(\.path))
        let question = "Run this setup?"
        // `.drakkar/workspace/serve.sh` came after the setup was allowed: the setup is asked about again.
        try await s.step("Press ⌘N (claude in a new workspace)", within: .seconds(30)) {
            try s.user.press("n", .command, in: window)
        } expect: {
            let dialog = try s.ui.requireDialog(question, in: window)
            _ = try s.ui.label("Changed since you approved: .drakkar/workspace/serve.sh", in: window, inside: dialog)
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

        try await AgentFilesScenario.reviewToMerge(
            within: .seconds(30),
            showing: "SYNCED FILES",
            project: project,
            window: window,
            s: s
        )

        var sawNotice = false
        try await s.step("Click Merge", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Merge into", in: window)
            try s.user.press(try s.ui.button("Merge", in: window, inside: dialog))
        } expect: {
            if s.noticeTells("synced files updated: 1", in: window) { sawNotice = true }
            try s.check(s.disk.exists(repo.appending(path: "cart.txt")), "the merge in main", got: "not merged")
            try ScenarioCheckFailure.requireEqual(try s.disk.read(notes, in: repo), notesEdited, "main's \(notes)")
            try s.check(sawNotice, "the merged notice telling synced files updated: 1", got: "none yet")
        }
        await s.shot("synced-merged", of: window)
    }

    /// A synced line of the user's own git sees says `Visible to git: new workspaces don’t get it`, one claude
    /// saved says `Waits for you: git sees it`, each with the link Ignore on this Mac; the user's link puts it
    /// in `.git/info/exclude` and its warning goes, the other's stays.
    static func visibleToGitRows(
        project: ProjectStore,
        repo: URL,
        workspace: WorkspaceModel,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let ownFile = "todo.txt"
        let agentFile = "agent.env"
        let ownWarning = "Visible to git: new workspaces don’t get it"
        let agentWarning = "Waits for you: git sees it"
        let pane = try s.found(project.tabState.tab(for: workspace)?.agentPane, "the workspace's claude pane")
        try await s.prepare(
            "shop has \(ownFile) and \(agentFile), neither ignored nor tracked; the user syncs \(ownFile) (Add file or "
                + "folder's open panel is beyond a scenario)"
        ) {
            try s.disk.write("- ship it\n", to: ownFile, in: repo)
            try s.disk.write("TOKEN=shop\n", to: agentFile, in: repo)
            let shown = project.settings.snapshot()
            let saved = project.settings.saveWorkspaceSettings(
                setup: shown.setup,
                teardown: shown.teardown,
                copy: shown.copy,
                sync: shown.sync + [ownFile],
                removedPresets: shown.removedPresets,
                shown: shown
            )
            try s.check(saved, "the copy list saved", got: "refused")
        }
        try await s.prepare("The workspace's claude saves the copy list with \(agentFile) synced") {
            let settings = project.settings.snapshot()
            let copy: [Any] =
                settings.copy + (settings.sync + [agentFile]).map { ["path": $0, "mode": CopyMode.sync.rawValue] }
            let reply = try await callTool(
                WorkspaceSettingsMCPTools.saveWorkspaceSettings,
                ["copy": copy],
                as: pane,
                s: s
            )
            try s.check(
                reply.contains(#"{\"path\":\"\#(agentFile)\",\"reason\":\"Waits for the user's Allow"#),
                "\(agentFile) waiting in the reply",
                got: reply
            )
        }

        try await openSheet(window: window, s: s) {
            for path in [ownFile, agentFile] { try requireMode(.sync, of: try copyRow(path, in: window, s: s), path) }
            try ScenarioCheckFailure.requireEqual(try warning(under: ownFile, in: window, s: s), ownWarning, ownFile)
            try ScenarioCheckFailure.requireEqual(
                try warning(under: agentFile, in: window, s: s),
                agentWarning,
                agentFile
            )
        }
        await s.shot("visible-to-git", of: window)

        try await s.step("Click Ignore on this Mac under \(ownFile)") {
            try s.user.press(try ignoreLink(under: ownFile, in: window, s: s))
        } expect: {
            let exclude = try s.disk.read(".git/info/exclude", in: repo)
            try s.check(
                exclude.split(separator: "\n").contains("/\(ownFile)"),
                "/\(ownFile) in .git/info/exclude",
                got: exclude
            )
            try s.check(!s.ui.showsText(ownWarning, in: window), "no warning under \(ownFile)", got: "still there")
            try requireMode(.sync, of: try copyRow(ownFile, in: window, s: s), ownFile)
            try ScenarioCheckFailure.requireEqual(
                try warning(under: agentFile, in: window, s: s),
                agentWarning,
                agentFile
            )
            try ScenarioCheckFailure.requireEqual(
                project.settings.snapshot().pendingSync,
                [agentFile],
                "the waiting lines"
            )
        }

        try await s.step("Click Done") {
            try s.user.press(try s.ui.accessibleButton("Done", in: window))
        } expect: {
            try s.check(!s.ui.showsText("Only you see these settings.", in: window), "the sheet closed", got: "open")
        }
    }

    /// Copied lines of the user's own that git sees warn, and Ignore on this Mac hides only their files.
    ///
    /// A copied line of the user's own git sees says `Visible to git: workspaces show it as uncommitted`; the
    /// default line `.env*`, shown once it finds a file, with `.env.example` tracked and `.env.testing` neither
    /// tracked nor ignored, says
    /// `1 file visible to git: uncommitted in workspaces` and its link names `.env.testing`. Ignore on this Mac
    /// puts `/seed.sql`, then only `/.env.testing`, in `.git/info/exclude`: not the pattern, not the tracked file.
    static func visibleToGitCopyRows(project: ProjectStore, repo: URL, window: NSWindow, s: ScenarioContext)
        async throws
    {
        let seed = "seed.sql"
        let pattern = ".env*"
        let testing = ".env.testing"
        let example = ".env.example"
        let seedWarning = "Visible to git: workspaces show it as uncommitted"
        let patternWarning = "1 file visible to git: uncommitted in workspaces"
        try await s.prepare(
            "shop tracks \(example) and has \(seed) and \(testing), neither ignored nor tracked; the user copies "
                + "\(seed) (Add file or folder's open panel is beyond a scenario); \(pattern) is a line by default"
        ) {
            // Only the example is committed: agent.env still waits for the user, untracked.
            try s.disk.write("TOKEN=\n", to: example, in: repo)
            _ = try await s.disk.git(["add", example], in: repo)
            _ = try await s.disk.git(["commit", "-q", "-m", "Describe the env"], in: repo)
            try s.disk.write("TOKEN=test\n", to: testing, in: repo)
            try s.disk.write("insert into carts values (1);\n", to: seed, in: repo)
            let shown = project.settings.snapshot()
            try s.check(shown.copy.contains(pattern), "\(pattern) in the copy list", got: "\(shown.copy)")
            let saved = project.settings.saveWorkspaceSettings(
                setup: shown.setup,
                teardown: shown.teardown,
                copy: shown.copy + [seed],
                sync: shown.sync,
                removedPresets: shown.removedPresets,
                shown: shown
            )
            try s.check(saved, "the copy list saved", got: "refused")
        }

        try await openSheet(window: window, s: s) {
            for path in [seed, pattern] { try requireMode(.copy, of: try copyRow(path, in: window, s: s), path) }
            try ScenarioCheckFailure.requireEqual(try warning(under: seed, in: window, s: s), seedWarning, seed)
            let shown = try warning(under: pattern, in: window, s: s)
            try ScenarioCheckFailure.requireEqual(shown, patternWarning, pattern)
            let link = try ignoreLink(under: pattern, in: window, s: s)
            let hint = (link.object.accessibilityHelp?() ?? nil) ?? ""
            try s.check(
                hint.contains(testing) && !hint.contains(example),
                "the link of \(pattern) naming \(testing) only",
                got: hint
            )
        }
        await s.shot("visible-to-git-copied", of: window)

        try await s.step("Click Ignore on this Mac under \(seed)") {
            try s.user.press(try ignoreLink(under: seed, in: window, s: s))
        } expect: {
            let exclude = try s.disk.read(".git/info/exclude", in: repo).split(separator: "\n")
            let lines = exclude.joined(separator: " | ")
            try s.check(exclude.contains("/\(seed)"), "/\(seed) in .git/info/exclude", got: lines)
            try s.check(!s.ui.showsText(seedWarning, in: window), "no warning under \(seed)", got: "still there")
            try requireMode(.copy, of: try copyRow(seed, in: window, s: s), seed)
            let shown = try warning(under: pattern, in: window, s: s)
            try ScenarioCheckFailure.requireEqual(shown, patternWarning, pattern)
        }

        try await s.step("Click Ignore on this Mac under \(pattern)") {
            try s.user.press(try ignoreLink(under: pattern, in: window, s: s))
        } expect: {
            let exclude = try s.disk.read(".git/info/exclude", in: repo).split(separator: "\n")
            try s.check(
                exclude.contains("/\(testing)"),
                "/\(testing) in .git/info/exclude",
                got: exclude.joined(separator: " | ")
            )
            for line in ["/\(example)", example, pattern, "/\(pattern)"] {
                try s.check(!exclude.contains(Substring(line)), "no \(line) in .git/info/exclude", got: "there")
            }
            try s.check(!s.ui.showsText(patternWarning, in: window), "no warning under \(pattern)", got: "still there")
            let status = try await s.disk.porcelainStatus(of: repo)
            for path in [seed, testing] {
                try s.check(!status.contains(path), "\(path) out of git status", got: status)
            }
        }

        try await s.step("Click Done") {
            try s.user.press(try s.ui.accessibleButton("Done", in: window))
        } expect: {
            try s.check(!s.ui.showsText("Only you see these settings.", in: window), "the sheet closed", got: "open")
        }
    }

    // MARK: - Helpers

    /// The warning under the copy line `path`: the first text after its ×.
    private static func warning(under path: String, in window: NSWindow, s: ScenarioContext) throws -> String {
        let (elements, index) = try afterRow(path, in: window, s: s)
        guard let next = elements[index...].first(where: { $0.role == .staticText }),
            next.name.hasPrefix("Visible to git") || next.name.hasPrefix("Waits for you")
                || next.name.contains("visible to git")
        else {
            throw ScenarioCheckFailure(expected: "a warning under \(path)", actual: s.ui.buttonSummary(in: window))
        }
        return next.name
    }

    /// Ignore on this Mac right after the warning under the copy line `path`.
    private static func ignoreLink(under path: String, in window: NSWindow, s: ScenarioContext) throws
        -> AccessibleElement
    {
        let warning = try warning(under: path, in: window, s: s)
        let (elements, index) = try afterRow(path, in: window, s: s)
        let start = try s.found(
            elements[index...].firstIndex { $0.role == .staticText && $0.name == warning },
            "the warning under \(path)"
        )
        let link = elements[(start + 1)...].first { $0.role == .button }
        guard let link, link.reads("Ignore on this Mac") else {
            throw ScenarioCheckFailure(
                expected: "Ignore on this Mac after the warning under \(path)",
                actual: link?.description ?? "no button"
            )
        }
        return link
    }

    /// The accessibility tree of the copy list's column of `window` and the index right after the × of the copy line
    /// `path`.
    private static func afterRow(_ path: String, in window: NSWindow, s: ScenarioContext) throws
        -> ([AccessibleElement], Int)
    {
        let elements = listColumn(in: window, s: s)
        let remove = try copyRow(path, in: window, s: s).remove
        let index = try s.found(
            elements.firstIndex { $0.object === remove.object },
            "the × of \(path)"
        )
        return (elements, index + 1)
    }

    /// Opens Workspace settings from ▾ next to New workspace, then checks `sheet` on it.
    private static func openSheet(
        window: NSWindow,
        s: ScenarioContext,
        sheet: () async throws -> Void
    ) async throws {
        try await clickMore(in: window, s: s)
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
        var copy: AccessibleElement
        var sync: AccessibleElement
        /// ×, which takes the line out.
        var remove: AccessibleElement
    }

    /// The accessibility tree of `window` without the machine's fields when they stand beside the copy list.
    ///
    /// VoiceOver reads the wide card by rows across both columns: a field level with a line would come between it and
    /// its controls or its warning.
    static func listColumn(in window: NSWindow, s: ScenarioContext) -> [AccessibleElement] {
        let elements = s.ui.accessibleElements(in: window)
        func left(of name: String) -> CGFloat? {
            elements.first { $0.role == .staticText && $0.name == name }?.object.accessibilityFrame?().minX
        }
        guard let fields = left(of: "Stored in"), let list = left(of: "Files for workspaces and agent copies"),
            fields > list + 1
        else { return elements }
        return elements.filter { ($0.object.accessibilityFrame?().minX ?? 0) < fields }
    }

    /// The line of the copy list whose path reads `title`: the buttons after it are `copy`, `sync`, ×.
    static func copyRow(_ title: String, in window: NSWindow, s: ScenarioContext) throws -> CopyRowControls {
        let elements = listColumn(in: window, s: s)
        guard let index = elements.firstIndex(where: { $0.role == .staticText && $0.name == title }) else {
            throw ScenarioCheckFailure(expected: "a \(title) row", actual: s.ui.buttonSummary(in: window))
        }
        let after = elements[(index + 1)...]
        let buttons = Array(after.filter { $0.role == .button }.prefix(3))
        guard buttons.count == 3, buttons[0].reads("copy"), buttons[1].reads("sync") else {
            throw ScenarioCheckFailure(
                expected: "copy, sync and × after \(title)",
                actual: buttons.map(\.description).joined(separator: " | ")
            )
        }
        let tag = after.first.flatMap { $0.role == .staticText ? $0.name : nil }
        return CopyRowControls(tag: tag, copy: buttons[0], sync: buttons[1], remove: buttons[2])
    }

    /// Fails unless the segment `mode` of `row` is the chosen one.
    static func requireMode(_ mode: CopyMode, of row: CopyRowControls, _ title: String) throws {
        let chosen = [row.copy, row.sync].filter(\.isSelected).map(\.name)
        try ScenarioCheckFailure.requireEqual(chosen, [mode.rawValue], "the mode of \(title)")
    }

    /// The preferences of shop that `project-preferences.json` of the scenario's data folder holds.
    static func storedPreferences(_ s: ScenarioContext) async throws -> ProjectPreferences {
        let support = s.root.url.appending(path: "support", directoryHint: .isDirectory)
        let preferences = await PreferencesFile(folder: support, log: .silent).loadPreferences()
        let shop = preferences.first { $0.root.lastPathComponent == "shop" }
        return try s.found(shop, "shop's preferences in project-preferences.json")
    }
}
#endif
