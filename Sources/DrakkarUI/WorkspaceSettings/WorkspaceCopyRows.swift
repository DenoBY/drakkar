import DrakkarModel
import DrakkarState
import Foundation

/// The lines of the copy list in Workspace settings and what they say.
extension WorkspaceSettingsForm {
    /// The lines of the copy list as shown: the synced first (the presets the project keeps out of git
    /// without a line of their own, then the synced lines), `.drakkar/workspace/` while Drakkar carries it, then the
    /// copied (the default rules that find something, then the rest), each in the list's order.
    ///
    /// A preset shows only while the project has it; a line that names `.drakkar/workspace/` never shows. With
    /// `order`, the lines keep the places it gives them, and the ones it lacks go last. A project on several machines
    /// shows what any of them has (`elsewhere`), so the list is the same whichever machine is picked.
    ///
    /// - Parameters:
    ///   - lines: The lines of the list, in the order they were read or added.
    ///   - removedPresets: The presets the user removed.
    ///   - disk: What the main checkout says about the lines and the presets.
    ///   - carriesDrakkarFolder: True while Drakkar brings `.drakkar/workspace/` itself.
    ///   - elsewhere: What every machine of the project that answered has of the list; empty on one machine.
    ///   - order: The places of the lines, by ``WorkspaceCopyRow/orderKey``; `nil` for the order above.
    /// - Returns: The rows top to bottom.
    static func copyRows(
        lines: [CopyRow],
        removedPresets: [String],
        disk: CopyListDisk,
        carriesDrakkarFolder: Bool,
        elsewhere: CopyListPresence = CopyListPresence(),
        order: [String]?
    ) -> [WorkspaceCopyRow] {
        let list = WorkspaceCopyList(rows: lines, removedPresets: removedPresets, presets: disk.presets)
        let facts = disk.facts
        let shown = lines.filter { line in
            if WorkspaceConfig.namesDrakkarFolder(line.path) { return false }
            if let preset = disk.preset(named: line.path) {
                return facts.preset(preset.path)?.exists == true || elsewhere.finds(preset.path)
            }
            return !disk.defaultCopy.contains(line.path) || finds(disk.match(line.path)) || elsewhere.finds(line.path)
        }
        func row(_ line: CopyRow) -> WorkspaceCopyRow { line.row(disk, elsewhere: elsewhere) }
        let here = Set(facts.shownPresets(of: list).map(\.path))
        let implicit = list.implicitPresets
            .filter { here.contains($0.path) || elsewhere.shownPresets.contains($0.path) }
            .map { CopyRow(path: $0.path, mode: .sync) }
        let synced = implicit + shown.filter { $0.mode == .sync }
        let copied = shown.filter { $0.mode == .copy }
        let defaults = copied.filter { disk.defaultCopy.contains($0.path) }
        let added = copied.filter { !disk.defaultCopy.contains($0.path) }
        let scripts =
            carriesDrakkarFolder || elsewhere.carriesDrakkarFolder
            ? [WorkspaceCopyRow(pattern: drakkarFolderTitle, title: drakkarFolderTitle, kind: .scripts)] : []
        let rows = synced.map(row) + scripts + (defaults + added).map(row)
        guard let order else { return rows }
        let places = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        return rows.enumerated()
            .sorted { lhs, rhs in
                let left = places[lhs.element.orderKey] ?? order.count
                let right = places[rhs.element.orderKey] ?? order.count
                return left == right ? lhs.offset < rhs.offset : left < right
            }
            .map(\.element)
    }

    /// The presets Add file or folder suggests (``CopyListFacts/suggestedPresets(for:)``), as the synced
    /// lines they become.
    static func suggestions(disk: CopyListDisk, list: WorkspaceCopyList) -> [WorkspaceCopyRow] {
        disk.facts.suggestedPresets(for: list).map { CopyRow(path: $0.path, mode: .sync).row(disk) }
    }

    // MARK: - Edits

    /// Gives `row` the mode `mode` in `draft`; synced only for a line that may be synced.
    static func setMode(_ mode: CopyMode, of row: WorkspaceCopyRow, in draft: inout WorkspaceSettingsDraft) {
        guard row.kind == .line, row.mode != mode, mode == .copy || row.canSync else { return }
        // Copied again, a folder keeps its `/`.
        draft.setMode(mode, of: mode == .copy ? row.title : row.pattern)
    }

    /// Adds the preset of a suggestion to `draft` as a synced line, at the end.
    static func addSuggestion(_ row: WorkspaceCopyRow, to draft: inout WorkspaceSettingsDraft) {
        guard let preset = row.preset else { return }
        draft.addRow(preset.path, mode: .sync)
    }

    /// Adds files or folders picked under `root` to `draft` as copied lines; a folder is written `name/`.
    ///
    /// A path the list already shows is left out, a preset synced without a line among them; so is
    /// `.drakkar/workspace/`, which Drakkar brings itself, and anything outside `root`.
    static func addPicked(_ urls: [URL], root: URL, to draft: inout WorkspaceSettingsDraft) {
        let base = root.standardizedFileURL.path(percentEncoded: false)
        for url in urls {
            let path = url.standardizedFileURL.path(percentEncoded: false)
            guard path.hasPrefix(base) else { continue }
            var relative = String(path.dropFirst(base.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !relative.isEmpty else { continue }
            if url.hasDirectoryPath { relative += "/" }
            guard draft.row(relative) == nil, !WorkspaceConfig.namesDrakkarFolder(relative) else { continue }
            draft.addRow(relative, mode: .copy)
        }
    }

    static func finds(_ match: CopyMatch?) -> Bool {
        switch match {
        case .files, .file, .folder, .unknown: true
        case .notFound, nil: false
        }
    }

    // MARK: - Texts

    /// What the copy list shows after a line: `2 files`, `1 file`, `folder`, `not found`.
    static func matchText(_ match: CopyMatch?) -> String {
        switch match {
        case .files(let count): count == 1 ? "1 file" : "\(count) files"
        case .folder: "folder"
        case .notFound: "not found"
        case .file, .unknown, nil: ""
        }
    }

    /// What a mode means, on hover over it.
    static func modeHint(_ mode: CopyMode) -> String {
        switch mode {
        case .copy: "Copied when a workspace or agent copy is made; edits stay there"
        case .sync: "A workspace brings edits back on Merge; agent copies share its files"
        }
    }

    /// Why sync is greyed out for the line `title`: git does not ignore it, or it is a pattern.
    static func cannotSyncHint(_ title: String) -> String {
        "Add \(title) to .gitignore to sync it"
    }

    /// The tooltip of × on `row`.
    static func removeHint(_ row: WorkspaceCopyRow) -> String {
        row.preset == nil
            ? "Stop copying \(row.title)"
            : "Stop syncing \(row.title): new workspaces won't get it unless it's in git"
    }

    /// Says what is wrong under a line git sees (``WorkspaceCopyRow/isVisibleToGit``).
    ///
    /// One an agent saved waits for the user; the user's own synced line does not reach new workspaces, a
    /// copied one shows there as uncommitted. A copied pattern counts the files git sees.
    static func visibleToGitWarning(_ row: WorkspaceCopyRow) -> String {
        guard row.mode == .copy, !WorkspaceCopyList.namesOnePath(row.pattern) else {
            if row.awaitsAllow { return "Waits for you: git sees it" }
            return row.mode == .sync
                ? "Visible to git: new workspaces don’t get it" : "Visible to git: workspaces show it as uncommitted"
        }
        let files = row.visiblePaths.count == 1 ? "1 file" : "\(row.visiblePaths.count) files"
        return row.awaitsAllow
            ? "Waits for you: git sees \(files)" : "\(files) visible to git: uncommitted in workspaces"
    }

    /// The link after ``visibleToGitWarning(_:)``.
    static let ignoreTitle = "Ignore on this Mac"
    /// The tooltip of Ignore on this Mac.
    static let ignoreHint = "Adds it to .git/info/exclude on this Mac; nothing is committed"

    /// The tooltip of Ignore on this Mac under `row`: a copied pattern names the files it hides, the first
    /// ``ignoreHintNames`` of them.
    static func ignoreHint(for row: WorkspaceCopyRow) -> String {
        guard row.mode == .copy, !WorkspaceCopyList.namesOnePath(row.pattern), !row.visiblePaths.isEmpty else {
            return ignoreHint
        }
        let paths = row.visiblePaths
        let named = paths.prefix(ignoreHintNames)
        let listed =
            paths.count > named.count
            ? named.joined(separator: ", ") + " and \(paths.count - named.count) more"
            : named.dropLast().joined(separator: ", ") + (named.count > 1 ? " and " : "") + (named.last ?? "")
        return "Adds \(listed) to .git/info/exclude on this Mac; nothing is committed"
    }

    /// How many files the tooltip of Ignore on this Mac names before `and 3 more`.
    static let ignoreHintNames = 5

    /// The link after `not on dev-1` beside a line some machines of the project lack.
    static let sendTitle = "Send"

    /// The tooltip of Send: `Sends it from this Mac to dev-1 and nas now`.
    static func sendHint(from source: String, to targets: [String]) -> String {
        let last = targets.last ?? ""
        let names = targets.count > 1 ? targets.dropLast().joined(separator: ", ") + " and " + last : last
        return "Sends it from \(source) to \(names) now"
    }

    /// An item of the menu of Send: `Send to dev-1`.
    static func sendToTitle(_ machine: String) -> String {
        "Send to \(machine)"
    }

    /// The last item of the menu of Send to several machines.
    static let sendToAllTitle = "Send to all of them"
    /// Why Send is grey in the menu of a line every machine has.
    static let onEveryMachineNote = "on every machine"
    /// Why Send is grey in the menu of a line no machine has.
    static let onNoMachineNote = "not on any machine"

    /// `not on 2 machines` beside a line several machines lack.
    static func notOnMachines(_ count: Int) -> String {
        "not on \(count) machines"
    }

    /// The tooltip of `not on 2 machines` and of its Send: `Not on dev-1, nas`.
    static func notOnHint(_ machines: [String]) -> String {
        "Not on " + machines.joined(separator: ", ")
    }

    /// What the caption of the copy list of a project on several machines begins with.
    static let machinesCopyLead = "Each machine copies its own files; a name missing on a machine is skipped there."

    /// The tooltip of a preset's tag: who reads the file.
    static func tagHint(_ preset: SyncPreset) -> String {
        "\(preset.reader) reads it"
    }

    /// The tooltip of a suggested preset in the menu of Add file or folder.
    static let suggestionHint = "Adds it as sync"
    /// The last row of the menu of Add file or folder: the system's open panel.
    static let chooseFilesTitle = "Choose file or folder…"
    /// The tooltip of Add file or folder.
    static let addHint = "Pick an untracked file or folder of the project"

    /// What copy and sync do: the help under ⓘ beside the copy list.
    static let copyHelp = [
        "Copy: made once, edits stay. Sync: edits come back on Merge; agent copies use the original.",
        "Folders are cloned on APFS: no extra space, a big one takes a few seconds.",
    ]

    /// Where the list comes from: the repository's files, or the agents' copy-list files it also reads; empty when
    /// neither.
    static func copySource(fromRepository: Bool, copyListFiles: [String]) -> String {
        let files = copyListFiles.joined(separator: " or ")
        return fromRepository
            ? "The list comes from the repository: "
                + ([WorkspaceConfig.relativePath] + copyListFiles).joined(separator: " or ") + "."
            : files.isEmpty ? "" : "Also reads \(files) if there is one."
    }

    /// The caption under the head of the copy list of a project on several machines: what a machine lacking a name
    /// does, then where the list comes from.
    static func machinesCopyCaption(fromRepository: Bool, copyListFiles: [String]) -> String {
        let source = copySource(fromRepository: fromRepository, copyListFiles: copyListFiles)
        return source.isEmpty ? machinesCopyLead : machinesCopyLead + " " + source
    }
}

/// What the main checkout says about the copy list: which lines may be synced, the presets, what each
/// line finds.
struct CopyListDisk: Hashable {
    var facts = CopyListFacts()
    /// What each pattern finds, by the pattern as asked.
    var matches: [String: CopyMatch] = [:]
    /// Every agent's presets (``AgentRegistry/presets``).
    var presets: [SyncPreset] = []
    /// The lines a project copies when it names none (``AgentRegistry/defaultCopy``).
    var defaultCopy: [String] = []

    /// The preset a line names, such as `.claude` for `/.claude/`; `nil` for any other line.
    func preset(named line: String) -> SyncPreset? {
        let path = WorkspaceCopyList.normalizedPath(line)
        return presets.first { $0.path == path }
    }

    /// What `pattern` finds, asked as written, normalized or as a folder: a line keeps its match when its
    /// mode drops or brings back the `/`.
    func match(_ pattern: String) -> CopyMatch? {
        let path = WorkspaceCopyList.normalizedPath(pattern)
        return matches[pattern] ?? matches[path] ?? matches[path + "/"]
    }

    /// True when the line `pattern` may be synced: one path git ignores, a preset by its own facts.
    func canSync(_ pattern: String) -> Bool {
        if let preset = preset(named: pattern) { return facts.preset(preset.path)?.isIgnored == true }
        let path = WorkspaceCopyList.normalizedPath(pattern)
        return WorkspaceCopyList.namesOnePath(pattern)
            && facts.syncable.contains { WorkspaceCopyList.normalizedPath($0) == path }
    }
}

/// What the machines of a project on several machines have of its copy list: the list shows a line any of them has,
/// so it is the same whichever machine is picked.
struct CopyListPresence: Hashable {
    /// What some machine finds for each line and preset, by normalized path.
    var matches: [String: CopyMatch] = [:]
    /// The presets some machine has out of git or untracked: the list shows them synced without a line.
    var shownPresets: Set<String> = []
    /// True when some machine brings `.drakkar/workspace/` into its copies.
    var carriesDrakkarFolder = false

    /// True when some machine finds the line `pattern`.
    func finds(_ pattern: String) -> Bool {
        WorkspaceSettingsForm.finds(matches[WorkspaceCopyList.normalizedPath(pattern)])
    }

    /// The union of what each machine answered: a line found anywhere, the first machine's match for it.
    ///
    /// - Parameters:
    ///   - found: What each machine finds, by the line as asked.
    ///   - facts: Each machine's facts of the presets.
    ///   - carries: Whether each machine brings `.drakkar/workspace/` into its copies.
    /// - Returns: What the list shows of them all.
    static func union(found: [[String: CopyMatch]], facts: [CopyListFacts], carries: [Bool]) -> CopyListPresence {
        var presence = CopyListPresence(carriesDrakkarFolder: carries.contains(true))
        for matches in found {
            for (pattern, match) in matches where WorkspaceSettingsForm.finds(match) {
                let path = WorkspaceCopyList.normalizedPath(pattern)
                if !WorkspaceSettingsForm.finds(presence.matches[path]) { presence.matches[path] = match }
            }
        }
        for machine in facts {
            for preset in machine.presets {
                let path = preset.preset.path
                if preset.exists, presence.matches[path] == nil {
                    presence.matches[path] = preset.preset.isFolder ? .folder : .file
                }
                if preset.isAvailable || machine.visibleToGit.contains(path) { presence.shownPresets.insert(path) }
            }
        }
        return presence
    }
}

extension CopyRow {
    /// The row that shows the line: its title as the machine that has it names it, a folder with its `/`.
    fileprivate func row(_ disk: CopyListDisk, elsewhere: CopyListPresence = CopyListPresence()) -> WorkspaceCopyRow {
        let preset = disk.preset(named: path)
        let match = disk.match(path)
        let normalized = WorkspaceCopyList.normalizedPath(path)
        let isFolder = WorkspaceSettingsForm.finds(match) ? match == .folder : elsewhere.matches[normalized] == .folder
        let title = mode == .sync || preset != nil ? (isFolder ? normalized + "/" : normalized) : path
        let visiblePaths = mode == .copy ? disk.facts.visiblePaths(copyLine: path) : []
        return WorkspaceCopyRow(
            pattern: path,
            title: title,
            kind: .line,
            mode: mode,
            preset: preset,
            meta: preset == nil ? WorkspaceSettingsForm.matchText(match) : "",
            canSync: disk.canSync(path),
            isVisibleToGit: mode == .sync ? disk.facts.isVisibleToGit(path) : !visiblePaths.isEmpty,
            awaitsAllow: mode == .sync ? disk.facts.awaitsAllow(path) : disk.facts.awaitsAllow(copyLine: path),
            visiblePaths: visiblePaths
        )
    }
}
