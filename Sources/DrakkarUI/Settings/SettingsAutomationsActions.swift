import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import Foundation
import Observation

/// What Settings › Automations does: reads the folders for the page and changes them, one change after another,
/// each building on what the one before wrote.
@Observable
final class AutomationsPageUI {
    @ObservationIgnored let model: SettingsModel
    @ObservationIgnored private let saves = FlowSaveQueue()
    @ObservationIgnored private var reads = 0

    init(model: SettingsModel) {
        self.model = model
    }

    var automations: AutomationsStore { model.app.automations }
    var state: AutomationsPageState { model.automationsPage }

    /// The row selected.
    var selected: AutomationEntry? {
        state.selection.flatMap { automations.entry(slug: $0.slug) }
    }

    // MARK: - Reading

    /// Reads the files and the runs of every automation, and keeps the selection on a row that exists.
    func reload() async {
        reads += 1
        let current = reads
        let entries = automations.entries
        state.settle(on: entries)
        state.forget(except: Set(entries.map(\.slug)))
        for entry in entries {
            let rows = try? await automations.files(of: entry.slug)
            guard current == reads else { return }
            if let rows { state.keep(files: rows, of: entry.slug) }
        }
        await reloadRuns()
    }

    /// Reads every automation's records again.
    func reloadRuns() async {
        for entry in automations.entries {
            guard let id = entry.automation?.id else { continue }
            state.keep(runs: await automations.runs(of: id), of: id)
        }
    }

    /// Reads a file for its editor.
    func loadText(_ path: String, in slug: String) async {
        let key = AutomationsPageState.textKey(slug, path)
        do throws(AutomationActionError) {
            state.keep(text: try await automations.read(path, in: slug), at: key)
        } catch {
            state.keep(unreadable: error.description, at: key)
        }
    }

    private func refreshFiles(of slug: String) async {
        if let rows = try? await automations.files(of: slug) { state.keep(files: rows, of: slug) }
    }

    // MARK: - Doing

    /// Ends typing in a field or the editor, which saves it before what comes next.
    func endEditing() {
        model.window?.makeFirstResponder(nil)
    }

    /// Runs a change in turn; what it throws shows in the panel's head.
    private func perform(_ work: @escaping @MainActor () async throws -> Void) {
        saves.run { [self] in
            do {
                state.problem = nil
                try await work()
            } catch {
                state.problem = String(describing: error)
            }
        }
    }

    /// Runs a change in turn on the settings of `slug`.
    func change(_ slug: String, _ edit: @escaping (inout Automation) -> Void) {
        perform { [automations] in
            guard let entry = automations.entry(slug: slug), var automation = entry.automation else { return }
            let before = automation
            edit(&automation)
            guard automation != before else { return }
            try await automations.edit(slug, shown: entry.hash, edits: [.settings(automation)])
        }
    }

    /// `+ Add`: a new automation on the machine of the row selected in the tree, this Mac without one; its name ready
    /// to be typed.
    func add() {
        let machine = state.selection.flatMap { automations.machine(ofRow: $0.slug) }
        perform { [self] in
            let automation = Automation(
                id: UUID(),
                name: automations.newAutomationName,
                schedule: .manual,
                model: Self.newModel
            )
            let entry = try await automations.create(automation, prompt: Self.newPrompt, on: machine)
            await reload()
            state.select(slug: entry.slug)
            state.expanded.insert(entry.slug)
            state.section = .general
            state.focusesName = true
        }
    }

    private static let newPrompt = "What should the agent do on each run?"
    /// The model a new automation starts with.
    private static let newModel = FlowRole.Model.sonnet.rawValue

    /// Renames the automation; a name that can't be taken never gets here.
    func rename(_ slug: String, to name: String) {
        perform { [automations] in try await automations.rename(slug, to: name) }
    }

    /// Allow of what the yellow block shows.
    func allow(_ entry: AutomationEntry, shown request: AutomationAllowRequest) {
        perform { [self] in
            try await automations.allow(entry.slug, shown: request.hash)
            model.app.noticeCenter.post(
                .message(
                    NoticeMessage(
                        .done,
                        title: "\(entry.displayName) allowed",
                        detail: allowedDetail(of: automations.entry(slug: entry.slug))
                    )
                ),
                category: nil,
                in: .settings
            )
        }
    }

    private func allowedDetail(of entry: AutomationEntry?) -> String {
        guard let entry, entry.isEnabled else { return "It stays off until you check it in the list." }
        guard automations.mode != .off, let automation = entry.automation,
            let next = AutomationsPage.nextRun(of: automation, now: Date())
        else { return "It runs only with Run now." }
        return "Next run: \(next)."
    }

    /// The tick of a row.
    func toggleTick(_ entry: AutomationEntry) {
        perform { [automations] in try await automations.setEnabled(!entry.isEnabled, slug: entry.slug) }
    }

    /// `Run now`, which works without a tick.
    func runNow(_ entry: AutomationEntry) {
        guard let id = entry.automation?.id else { return }
        perform { [automations] in try await automations.runNow(id) }
    }

    /// `Stop`: this run only.
    func stop(_ run: AutomationRun) {
        perform { [automations] in try await automations.stop(run.id) }
    }

    /// Chooses when automations run; `Off` also stops what runs.
    func setMode(_ mode: AutomationRunMode) {
        perform { [self] in
            let stopped = mode == .off ? automations.running.count : 0
            try await automations.setMode(mode)
            guard stopped > 0 else { return }
            model.app.noticeCenter.post(
                .message(
                    NoticeMessage(
                        .error,
                        title: stopped == 1 ? "Stopped 1 run" : "Stopped \(stopped) runs",
                        detail: "Nothing runs on schedule. Run now still works."
                    )
                ),
                category: nil,
                in: .settings
            )
        }
    }

    /// `Delete` of the automation, with Undo.
    func delete(_ entry: AutomationEntry) {
        perform { [automations] in try await automations.delete(entry.slug) }
    }

    // MARK: - Files

    private static func prefix(ofSkill skill: String?) -> String {
        skill.map { "\(AutomationsPage.skillsPrefix)\($0)/" } ?? ""
    }

    /// Saves the text of a file typed in its editor; an editor saves as it closes, and a file gone by then stays gone.
    func saveText(_ text: String, path: String, in slug: String) {
        guard state.files[slug]?.contains(where: { $0.path == path }) != false else { return }
        let data = Data(text.utf8)
        state.keep(text: data, at: AutomationsPageState.textKey(slug, path))
        perform { [automations] in try await automations.apply([.write(path: path, data: data)], in: slug) }
    }

    /// Saves what a `SKILL.md` says: its header's keys or its text under them, the rest as it is on disk.
    func changeSkillFile(_ skill: String, in slug: String, _ edit: @escaping (inout AutomationSkillFile) -> Void) {
        let path = "\(Self.prefix(ofSkill: skill))\(AutomationSkillFile.fileName)"
        perform { [self] in
            let data = try await automations.read(path, in: slug)
            var file = AutomationSkillFile(text: String(bytes: data, encoding: .utf8) ?? "")
            edit(&file)
            let written = Data(file.text.utf8)
            state.keep(text: written, at: AutomationsPageState.textKey(slug, path))
            try await automations.apply([.write(path: path, data: written)], in: slug)
        }
    }

    /// Gives the name typed in the tree, from the folder it was typed in.
    ///
    /// A name that can't be taken stays there with the reason. The file then opens as a click on its row does, its
    /// folders showing, unless another row was picked.
    func applyNaming(_ id: UUID) {
        guard let naming = state.naming, naming.id == id else { return }
        let typed = naming.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let path = FolderTreeNode.join(naming.folder, typed)
        if typed.isEmpty || path == naming.path {
            state.naming = nil
            return
        }
        let slug = naming.slug
        let rows = state.files[slug] ?? []
        let taken = naming.skill.map { AutomationsPage.skillFiles($0, in: rows).map(\.path) } ?? rows.map(\.path)
        if let problem = AutomationsPage.fileNameProblem(
            path,
            renaming: naming.path,
            taken: taken,
            skill: naming.skill != nil
        ) {
            state.naming?.problem = problem
            return
        }
        state.naming = nil
        let prefix = Self.prefix(ofSkill: naming.skill)
        let target = prefix + path
        let shown = state.shown
        let closesByItself = naming.path.map { state.litFile(in: slug) == prefix + $0 } ?? false
        perform { [self] in
            if let old = naming.path {
                try await move(prefix + old, to: target, in: slug)
            } else {
                try await automations.apply([.write(path: target, data: Data())], in: slug)
            }
            await refreshFiles(of: slug)
            state.showRows(downTo: FolderTreeNode.folder(of: path), skill: naming.skill, in: slug)
            // Re-check after await: another row may have been picked. An open file renamed closes as its old name goes.
            let closed = AutomationShown(selection: shown.selection, openFile: nil)
            guard state.shown == shown || (closesByItself && state.shown == closed) else { return }
            if let skill = naming.skill {
                state.open(file: path, ofSkill: skill, in: slug)
            } else {
                state.open(file: path, in: slug)
            }
        }
    }

    private func move(_ path: String, to target: String, in slug: String) async throws {
        let data = try await automations.read(path, in: slug)
        let isExecutable = state.files[slug]?.first { $0.path == path }?.isExecutable ?? false
        var edits: [AutomationFolderEdit] = [
            .write(path: target, data: data, executable: isExecutable), .delete(path: path),
        ]
        if var automation = automations.entry(slug: slug)?.automation {
            let before = automation
            if automation.runFirst == path { automation.runFirst = target }
            if automation.runAfter == path { automation.runAfter = target }
            if automation != before { edits.append(.settings(automation)) }
        }
        try await automations.apply(edits, in: slug)
    }

    /// Delete of a file, with Undo.
    func deleteFile(_ path: String, in slug: String) {
        perform { [self] in
            let name = path.split(separator: "/").last.map(String.init) ?? path
            let data = try await automations.read(path, in: slug)
            let isExecutable = state.files[slug]?.first { $0.path == path }?.isExecutable
            var edits: [AutomationFolderEdit] = [.delete(path: path)]
            var restoring: [AutomationFolderEdit] = [.write(path: path, data: data, executable: isExecutable)]
            if let before = automations.entry(slug: slug)?.automation,
                before.runFirst == path || before.runAfter == path
            {
                var automation = before
                if automation.runFirst == path { automation.runFirst = nil }
                if automation.runAfter == path { automation.runAfter = nil }
                edits.append(.settings(automation))
                restoring.append(.settings(before))
            }
            let deletion = AutomationFilesDeletion(
                slug: slug,
                name: name,
                detail: "It went to the Trash.",
                restoring: restoring
            )
            try await automations.delete(deletion, edits: edits)
            await refreshFiles(of: slug)
        }
    }

    /// Delete of a skill with its folder, with Undo.
    func deleteSkill(_ name: String, in slug: String) {
        perform { [self] in
            let prefix = Self.prefix(ofSkill: name)
            let rows = (state.files[slug] ?? []).filter { $0.path.hasPrefix(prefix) }
            var restoring: [AutomationFolderEdit] = []
            for row in rows {
                let data = try await automations.read(row.path, in: slug)
                restoring.append(.write(path: row.path, data: data, executable: row.isExecutable))
            }
            var edits: [AutomationFolderEdit] = [.delete(path: String(prefix.dropLast()))]
            if let before = automations.entry(slug: slug)?.automation {
                var automation = before
                if automation.runFirst?.hasPrefix(prefix) == true { automation.runFirst = nil }
                if automation.runAfter?.hasPrefix(prefix) == true { automation.runAfter = nil }
                if automation != before {
                    edits.append(.settings(automation))
                    restoring.append(.settings(before))
                }
            }
            let deletion = AutomationFilesDeletion(
                slug: slug,
                name: name,
                detail: "Its folder went to the Trash.",
                restoring: restoring
            )
            try await automations.delete(deletion, edits: edits)
            state.select(slug: slug)
            await refreshFiles(of: slug)
        }
    }

    private func freeSkillName(_ wanted: String, in slug: String) -> String {
        let taken = Set(AutomationsPage.skills(in: state.files[slug] ?? []))
        guard taken.contains(wanted) else { return wanted }
        var number = 2
        while taken.contains("\(wanted)-\(number)") { number += 1 }
        return "\(wanted)-\(number)"
    }

    /// `New skill`: a skill with an empty `SKILL.md` showing under its row, its name ready to be typed.
    func newSkill(in slug: String) {
        perform { [self] in
            let name = freeSkillName("new-skill", in: slug)
            let file = AutomationSkillFile(name: name)
            let path = "\(Self.prefix(ofSkill: name))\(AutomationSkillFile.fileName)"
            try await automations.apply([.write(path: path, data: Data(file.text.utf8))], in: slug)
            await refreshFiles(of: slug)
            state.showRows(downTo: "", skill: name, in: slug)
            state.select(skill: name, in: slug)
            state.focusesName = true
        }
    }

    /// Copies a skill's files under a new name, its own `SKILL.md` naming it.
    private func copies(ofSkill name: String, to target: String, in slug: String) async throws -> [AutomationFolderEdit]
    {
        let prefix = Self.prefix(ofSkill: name)
        let targetPrefix = Self.prefix(ofSkill: target)
        var edits: [AutomationFolderEdit] = []
        for row in (state.files[slug] ?? []) where row.path.hasPrefix(prefix) {
            var data = try await automations.read(row.path, in: slug)
            if row.path == "\(prefix)\(AutomationSkillFile.fileName)" {
                var file = AutomationSkillFile(text: String(bytes: data, encoding: .utf8) ?? "")
                file["name"] = target
                data = Data(file.text.utf8)
            }
            let path = targetPrefix + row.path.dropFirst(prefix.count)
            edits.append(.write(path: path, data: data, executable: row.isExecutable))
        }
        return edits
    }

    /// `Duplicate` of a skill: the copy's files show under its row, its name ready to be typed.
    func duplicateSkill(_ name: String, in slug: String) {
        perform { [self] in
            let target = freeSkillName("\(name)-copy", in: slug)
            try await automations.apply(try await copies(ofSkill: name, to: target, in: slug), in: slug)
            await refreshFiles(of: slug)
            state.showRows(downTo: "", skill: target, in: slug)
            state.select(skill: target, in: slug)
            state.focusesName = true
        }
    }

    /// Why a skill can't be called what was typed, `nil` when it can.
    func skillNameProblem(_ typed: String, of name: String, in slug: String) -> String? {
        let target = AutomationsPage.skillSlug(typed)
        guard !target.isEmpty else { return "Couldn’t save: the name is empty" }
        let isTaken = target != name && AutomationsPage.skills(in: state.files[slug] ?? []).contains(target)
        return isTaken ? "Couldn’t save: the automation already has \(target)" : nil
    }

    /// Renames a skill: its folder moves, and `Run first` and `Run after` follow what lay in it.
    func renameSkill(_ name: String, to typed: String, in slug: String) {
        let target = AutomationsPage.skillSlug(typed)
        guard !target.isEmpty, target != name else { return }
        let shown = state.shown
        perform { [self] in
            let prefix = Self.prefix(ofSkill: name)
            var edits = try await copies(ofSkill: name, to: target, in: slug)
            edits.append(.delete(path: String(prefix.dropLast())))
            if let before = automations.entry(slug: slug)?.automation {
                var automation = before
                let moved = { (path: String?) -> String? in
                    guard let path, path.hasPrefix(prefix) else { return path }
                    return Self.prefix(ofSkill: target) + path.dropFirst(prefix.count)
                }
                automation.runFirst = moved(before.runFirst)
                automation.runAfter = moved(before.runAfter)
                if automation != before { edits.append(.settings(automation)) }
            }
            try await automations.apply(edits, in: slug)
            await refreshFiles(of: slug)
            let oldKey = AutomationsPageState.skillKey(slug, name)
            let newKey = AutomationsPageState.skillKey(slug, target)
            if state.expanded.remove(oldKey) != nil { state.expanded.insert(newKey) }
            // Re-check after await: another row may have been picked. The old name gone shows the automation by itself.
            let fellBack = AutomationShown(selection: .automation(slug: slug), openFile: nil)
            guard shown.selection == .skill(slug: slug, name: name), state.shown == shown || state.shown == fellBack
            else { return }
            if let open = shown.openFile {
                state.open(file: open, ofSkill: target, in: slug)
            } else {
                state.select(skill: target, in: slug)
            }
        }
    }

    /// Shows the file or folder at `path` of the automation in Finder.
    func reveal(_ path: String, in entry: AutomationEntry) {
        // A server's folder is not on this Mac: Finder has nothing to show.
        guard model.app.automations.machine(ofRow: entry.slug) == nil else { return }
        model.reveal(path.isEmpty ? entry.folder : entry.folder.appending(path: path))
    }
}

extension SettingsModel {
    /// The status bar's path on Settings › Automations: the selected one's folder, else where they all live.
    var automationsFooterPath: String {
        let folder =
            automationsPage.selection.flatMap { app.automations.entry(slug: $0.slug)?.folder } ?? automationsFolder
        guard let folder else { return "" }
        let path = (folder.standardizedFileURL.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath
        return path.hasSuffix("/") ? path : path + "/"
    }
}

/// `1 running · Stop all` of the status bar on Settings › Automations.
@MainActor
final class AutomationRunningLinks {
    private let running = ChromeButton(style: .link)
    private let stopAll = ChromeButton("Stop all", style: .link)
    private let dot = TextLabel(" · ", style: DesignTokens.Text.monoSmall, color: Theme.Color.textMuted)

    init() {
        running.textFont = DesignTokens.Text.monoSmall.nsFont
        stopAll.textFont = DesignTokens.Text.monoSmall.nsFont
    }

    /// The views to show now: none unless something runs and the page is shown.
    func views(model: SettingsModel) -> [NSView] {
        let automations = model.app.automations
        let count = automations.running.count
        guard model.page == .automations, count > 0 else { return [] }
        running.title = "\(count) running"
        running.onPress = { [weak automations] in
            automations?.showRunning()
        }
        stopAll.onPress = { [weak automations] in
            Task { try? await automations?.stopAll() }
        }
        return [running, dot, stopAll]
    }
}
