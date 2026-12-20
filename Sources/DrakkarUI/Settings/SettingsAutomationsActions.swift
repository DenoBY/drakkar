import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import Foundation
import Observation

/// A menu opened at the pointer over a row.
struct AutomationContextMenu: Equatable {
    /// The automation the row belongs to: a right click on a folder selects nothing.
    var slug: String
    var target: AutomationRowTarget
    var point: CGPoint
}

/// What Settings › Automations does: reads the folders for the page and changes them through ``writes``, keeping what
/// the page shows in step.
@Observable
final class AutomationsPageUI {
    /// The menu at the pointer, by ``SettingsModel/openMenu``.
    static let contextMenuID = "automations.ctx"
    static let modeMenuID = "automations.mode"

    var contextMenu: AutomationContextMenu?
    @ObservationIgnored let model: SettingsModel
    /// The page's writes, one after another.
    @ObservationIgnored let writes: AutomationWrites
    @ObservationIgnored private var reads = 0

    init(model: SettingsModel) {
        self.model = model
        let state = model.automationsPage
        writes = AutomationWrites(
            edits: AutomationFolderEdits(automations: model.app.automations) { state.files[$0] ?? [] },
            tell: { state.problem = $0 }
        )
    }

    var automations: AutomationsStore { model.app.automations }
    var state: AutomationsPageState { model.automationsPage }

    /// What the page writes in the automations' folders, from the files it read last.
    private var edits: AutomationFolderEdits { writes.edits }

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
            if let rows { keep(rows, of: entry.slug) }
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

    /// Reads a file for its editor; the text typed there and not yet saved stays.
    func loadText(_ path: String, in slug: String) async {
        let key = AutomationsPageState.textKey(slug, path)
        do throws(AutomationActionError) {
            state.keep(read: try await automations.read(path, in: slug), at: key)
        } catch {
            state.keep(unreadableRead: ErrorText.of(error), at: key)
        }
    }

    private func refreshFiles(of slug: String) async {
        if let rows = try? await automations.files(of: slug) { keep(rows, of: slug) }
    }

    /// Keeps the files of `slug` as read; the bar over the editor of an open file gone names the agent that saved last.
    private func keep(_ rows: [AutomationFileRow], of slug: String) {
        state.keep(files: rows, of: slug, changedBy: changer(of: slug))
    }

    /// The agent whose save makes the automation `slug` wait for Allow, `nil` when anything else changed it.
    private func changer(of slug: String) -> AgentKind? {
        automations.entry(slug: slug).flatMap(automations.author(of:))?.agent
    }

    // MARK: - Doing

    /// Ends typing in a field or the editor, which saves it before what comes next.
    func endEditing() {
        model.window?.makeFirstResponder(nil)
    }

    /// Runs a change in turn on the settings of `slug`.
    func change(_ slug: String, _ edit: @escaping (inout Automation) -> Void) {
        writes.perform { [automations] in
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
        writes.add(
            on: machine,
            reload: { [self] in await reload() },
            select: { [state] slug in
                state.select(slug: slug)
                state.expanded.insert(slug)
                state.section = .general
                state.focusesName = true
            }
        )
    }

    /// Renames the automation; a name that can't be taken never gets here.
    func rename(_ slug: String, to name: String) {
        writes.perform { [automations] in try await automations.rename(slug, to: name) }
    }

    /// Allow of what the yellow block shows.
    func allow(_ entry: AutomationEntry, shown request: AutomationAllowRequest) {
        writes.perform { [self] in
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
        writes.perform { [automations] in try await automations.setEnabled(!entry.isEnabled, slug: entry.slug) }
    }

    /// `Run now`, which works without a tick.
    func runNow(_ entry: AutomationEntry) {
        guard let id = entry.automation?.id else { return }
        writes.perform { [automations] in try await automations.runNow(id) }
    }

    /// `Stop`: this run only.
    func stop(_ run: AutomationRun) {
        writes.perform { [automations] in try await automations.stop(run.id) }
    }

    /// Chooses when automations run; `Off` also stops what runs.
    func setMode(_ mode: AutomationRunMode) {
        writes.perform { [self] in
            let stopped = mode == .off ? automations.running.count : 0
            try await automations.setMode(mode)
            guard stopped > 0 else { return }
            model.app.noticeCenter.post(
                .message(
                    NoticeMessage(
                        .error,
                        title: "Stopped " + plural(stopped, "run"),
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
        writes.perform { [automations] in try await automations.delete(entry.slug) }
    }

    // MARK: - Files

    /// Saves the text typed in a file's editor, unless the file on disk is no longer the version the editor grew from:
    /// then nothing is written, and the bar over the editor asks which version to keep.
    ///
    /// While the bar stands, nothing the editor does by itself writes the file.
    ///
    /// - Parameters:
    ///   - text: The editor's text.
    ///   - base: The text the editor last loaded or saved.
    ///   - file: The file the editor shows.
    func saveText(_ text: String, base: String, of file: AutomationEditedFile) {
        let key = file.key
        guard state.conflicts[key] == nil else { return }
        state.startSaving(shownData(text, of: file), at: key)
        writes.perform { [self] in
            defer { state.endSaving(at: key) }
            // Re-check after await: a save before this one may have found the disk changed.
            guard state.conflicts[key] == nil else { return }
            let disk = await edits.diskVersion(of: file)
            guard disk.kind == .changed(base) else {
                state.found(disk.kind, snapshot: disk.snapshot, at: key, agent: changer(of: file.slug))
                return
            }
            try await edits.write(text, of: file) { state.keep(text: $0, at: key) }
        }
    }

    /// Keep mine of the bar: writes the editor's text over the version on disk the bar showed; when the disk changed
    /// again meanwhile, nothing is written and the bar shows the newer version.
    func keepMine(_ text: String, of file: AutomationEditedFile) {
        let key = file.key
        guard let shown = state.conflicts[key], shown.canKeepMine else { return }
        state.startSaving(shownData(text, of: file), at: key)
        writes.perform { [self] in
            defer { state.endSaving(at: key) }
            // Re-check after await: the bar may have been answered meanwhile.
            guard state.conflicts[key] == shown else { return }
            let disk = await edits.diskVersion(of: file)
            // Take the disk version clicked during the read wins: nothing is written over it.
            guard state.conflicts[key] == shown else { return }
            guard disk.kind == shown.kind else {
                state.found(disk.kind, snapshot: disk.snapshot, at: key, agent: changer(of: file.slug))
                return
            }
            try await edits.write(text, of: file, over: shown.kind) { state.keep(text: $0, at: key) }
            state.resolve(key)
        }
    }

    /// Take the disk version of the bar: the editor shows the version on disk the bar showed, the typed text gone.
    func takeDiskVersion(of file: AutomationEditedFile) {
        let key = file.key
        guard let text = state.conflicts[key]?.text else { return }
        state.resolve(key)
        state.keep(text: shownData(text, of: file), at: key)
        Task { await loadText(file.path, in: file.slug) }
    }

    /// Close of the bar over a file gone from disk or no longer text: the editor lets go of its text unwritten.
    func closeConflicted(_ file: AutomationEditedFile) {
        state.closeConflicted(file.key, of: file.slug)
        Task { await loadText(file.path, in: file.slug) }
    }

    /// The bytes of the file whose editor shows `text`: a `SKILL.md` keeps the header the page last read.
    private func shownData(_ text: String, of file: AutomationEditedFile) -> Data {
        AutomationFolderEdits.shownData(text, of: file, lastRead: state.texts[file.key])
    }

    /// Saves what a `SKILL.md` says: its header's keys or its text under them, the rest as it is on disk.
    func changeSkillFile(_ skill: String, in slug: String, _ edit: @escaping (inout AutomationSkillFile) -> Void) {
        writes.perform { [self] in
            try await edits.changeSkillFile(skill, in: slug, edit) { state.keep(text: $0, at: $1) }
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
        let prefix = AutomationFolderEdits.prefix(ofSkill: naming.skill)
        let target = prefix + path
        let shown = state.shown
        let closesByItself = naming.path.map { state.litFile(in: slug) == prefix + $0 } ?? false
        writes.perform { [self] in
            if let old = naming.path {
                try await edits.move(prefix + old, to: target, in: slug)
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

    /// Delete of a file, with Undo.
    func deleteFile(_ path: String, in slug: String) {
        writes.perform { [self] in
            try await edits.deleteFile(path, in: slug)
            await refreshFiles(of: slug)
        }
    }

    /// Delete of a skill with its folder, with Undo.
    func deleteSkill(_ name: String, in slug: String) {
        writes.perform { [self] in
            try await edits.deleteSkill(name, in: slug)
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
        writes.perform { [self] in
            let name = freeSkillName("new-skill", in: slug)
            try await edits.newSkill(name, in: slug)
            await refreshFiles(of: slug)
            state.showRows(downTo: "", skill: name, in: slug)
            state.select(skill: name, in: slug)
            state.focusesName = true
        }
    }

    /// `Duplicate` of a skill: the copy's files show under its row, its name ready to be typed.
    func duplicateSkill(_ name: String, in slug: String) {
        writes.perform { [self] in
            let target = freeSkillName("\(name)-copy", in: slug)
            try await edits.duplicateSkill(name, as: target, in: slug)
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
        writes.perform { [self] in
            try await edits.renameSkill(name, to: target, in: slug)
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
        let selected = automationsPage.selection.flatMap { app.automations.entry(slug: $0.slug) }
        let folder = automationsFolder.map { PathKey.tilde(PathKey.standard($0), home: .homeDirectory) }
        guard let path = selected.map(app.shownFolder(ofAutomation:)) ?? folder else { return "" }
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
        stopAll.onPress = { [weak model] in
            guard let model else { return }
            Task { await Self.stopAll(in: model) }
        }
        return [running, dot, stopAll]
    }

    /// `Stop all`; what it throws shows in the panel's head, as the page's own actions do.
    static func stopAll(in model: SettingsModel) async {
        do {
            model.automationsPage.problem = nil
            try await model.app.automations.stopAll()
        } catch {
            model.automationsPage.problem = ErrorText.of(error)
        }
    }
}
