import DrakkarModel
import Foundation

/// The lines of the copy list in Workspace settings and what they say.
extension WorkspaceSettingsForm {
    /// The lines of the copy list as shown: those every machine shares first, then the machine's own, each group in
    /// the order ``arranged(_:order:)`` gives.
    ///
    /// The shared lines show `.drakkar/workspace/` among them while it is shared; the own list shows the presets the
    /// project keeps out of git without a line of their own, and `.drakkar/workspace/` while Drakkar carries it and no
    /// machine shares it. A preset shows only while the machine has it; a line that names `.drakkar/workspace/` never
    /// shows. With `order`, the lines keep the places it gives them in their group, and the ones it lacks go last.
    ///
    /// - Parameters:
    ///   - lines: The lines of the machine's own list, in the order they were read or added.
    ///   - removedPresets: The presets the machine's own list removed.
    ///   - shared: The lines every machine keeps the same.
    ///   - disk: What the main checkout says about the lines and the presets.
    ///   - carriesDrakkarFolder: True while Drakkar brings `.drakkar/workspace/` itself.
    ///   - order: The places of the lines, by ``WorkspaceCopyRow/orderKey``; `nil` for the order above.
    /// - Returns: The rows top to bottom.
    package static func copyRows(
        lines: [CopyRow],
        removedPresets: [String],
        shared: SharedCopyList = SharedCopyList(),
        disk: CopyListDisk,
        carriesDrakkarFolder: Bool,
        order: [String]?
    ) -> [WorkspaceCopyRow] {
        let own = WorkspaceCopyList(rows: lines, removedPresets: removedPresets, presets: disk.presets)
        let list = shared.joined(with: own)
        let facts = disk.facts
        let scripts = WorkspaceCopyRow(pattern: drakkarFolderTitle, title: drakkarFolderTitle, kind: .scripts)
        var sharedRows = shared.rows.filter { !WorkspaceConfig.namesDrakkarFolder($0.path) }
            .map { $0.row(disk) }
        if shared.drakkarFolder { sharedRows.insert(scripts, at: shared.sync.count) }
        let shown = lines.filter { line in
            if shared.contains(line.path) || WorkspaceConfig.namesDrakkarFolder(line.path) { return false }
            if let preset = disk.preset(named: line.path) { return facts.preset(preset.path)?.exists == true }
            return !disk.defaultCopy.contains(line.path) || finds(disk.match(line.path))
        }
        func row(_ line: CopyRow) -> WorkspaceCopyRow { line.row(disk) }
        let here = Set(facts.shownPresets(of: list).map(\.path))
        let implicit = list.implicitPresets
            .filter { here.contains($0.path) }
            .map { CopyRow(path: $0.path, mode: .sync) }
        let synced = implicit + shown.filter { $0.mode == .sync }
        let copied = shown.filter { $0.mode == .copy }
        let defaults = copied.filter { disk.defaultCopy.contains($0.path) }
        let added = copied.filter { !disk.defaultCopy.contains($0.path) }
        let ownScripts = carriesDrakkarFolder && !shared.drakkarFolder ? [scripts] : []
        let ownRows = synced.map(row) + ownScripts + (defaults + added).map(row)
        let marked = sharedRows.map { row in
            var row = row
            row.isShared = true
            return row
        }
        return arranged(marked, order: order) + arranged(ownRows, order: order)
    }

    /// The lines an agent asked every machine to keep the same, as the shared lines show them, each waiting for Allow.
    package static func askedRows(_ asked: SharedCopyList, disk: CopyListDisk) -> [WorkspaceCopyRow] {
        asked.rows.filter { !WorkspaceConfig.namesDrakkarFolder($0.path) }
            .map { line in
                var row = line.row(disk)
                row.isShared = true
                row.isAsked = true
                row.awaitsAllow = true
                row.isVisibleToGit = false
                row.visiblePaths = []
                return row
            }
    }

    /// The lines of one group in the order the card shows them, each under the line whose folder holds it.
    ///
    /// Folders come first, then files, each by name ignoring case and the closing `/`, names starting with `.` first:
    /// the hidden folders and files a project keeps together at the top of each part. A line inside the folder of another line of the group stands right under it, a step in,
    /// by the rest of its path (``WorkspaceCopyRow/shortName``); the nearest folder holds it. With `order`, taken when
    /// the card opened, the lines keep the places it gives them and the ones it lacks go last, so nothing moves while
    /// the card is open; a line stands under its folder only while nothing else came between them.
    ///
    /// - Parameters:
    ///   - rows: The lines of the group, in the order they were read or added.
    ///   - order: The places of the lines, by ``WorkspaceCopyRow/orderKey``; `nil` for the order above.
    /// - Returns: The rows top to bottom, with their steps and short names.
    package static func arranged(_ rows: [WorkspaceCopyRow], order: [String]?) -> [WorkspaceCopyRow] {
        let paths = rows.map { WorkspaceCopyList.normalizedPath($0.pattern) }
        // The nearest folder line holding each line.
        let parents: [Int?] = rows.indices.map { index in
            rows.indices
                .filter { other in
                    other != index && rows[other].namesFolder && paths[index] != paths[other]
                        && WorkspaceCopyList.path(paths[index], isIn: paths[other])
                }
                .max { paths[$0].count < paths[$1].count }
        }
        // The path of a line from its folder's, without slashes around.
        func rest(_ index: Int) -> String {
            parents[index].map { String(paths[index].dropFirst(paths[$0].count + 1)) } ?? paths[index]
        }
        let sequence: [Int]
        if let order {
            let places = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
            sequence = rows.indices.sorted { lhs, rhs in
                let left = places[rows[lhs].orderKey] ?? order.count
                let right = places[rows[rhs].orderKey] ?? order.count
                return left == right ? lhs < rhs : left < right
            }
        } else {
            func sorted(_ indices: [Int]) -> [Int] {
                indices.sorted { lhs, rhs in
                    let (left, right) = (rows[lhs], rows[rhs])
                    if left.namesFolder != right.namesFolder { return left.namesFolder }
                    let (leftKey, rightKey) = (sortKey(rest(lhs)), sortKey(rest(rhs)))
                    return leftKey == rightKey ? lhs < rhs : leftKey < rightKey
                }
            }
            var walked: [Int] = []
            func walk(_ parent: Int?) {
                for index in sorted(rows.indices.filter { parents[$0] == parent }) {
                    walked.append(index)
                    walk(index)
                }
            }
            walk(nil)
            sequence = walked
        }
        // The lines a row stands under, nearest last: each a step in from the one before.
        var chain: [Int] = []
        return sequence.map { index in
            while let last = chain.last, last != parents[index] { chain.removeLast() }
            var row = rows[index]
            row.depth = chain.count
            // A folder keeps the `/` its title has.
            row.shortName = chain.isEmpty ? nil : rest(index) + (row.title.hasSuffix("/") ? "/" : "")
            chain.append(index)
            return row
        }
    }

    /// The key a path without slashes around sorts by: one starting with `.` first, then the path ignoring case.
    private static func sortKey(_ path: String) -> String {
        path.hasPrefix(".") ? "0" + path.dropFirst().lowercased() : "1" + path.lowercased()
    }

    /// The presets Add file or folder suggests (``CopyListFacts/suggestedPresets(for:)``), as the synced
    /// lines they become.
    package static func suggestions(disk: CopyListDisk, list: WorkspaceCopyList) -> [WorkspaceCopyRow] {
        disk.facts.suggestedPresets(for: list).map { CopyRow(path: $0.path, mode: .sync).row(disk) }
    }

    // MARK: - Edits

    /// Gives `row` the mode `mode` in `draft`; synced only for a line that may be synced.
    package static func setMode(_ mode: CopyMode, of row: WorkspaceCopyRow, in draft: inout WorkspaceSettingsDraft) {
        guard row.kind == .line, row.mode != mode, mode == .copy || row.canSync else { return }
        // Copied again, a folder keeps its `/`.
        draft.setMode(mode, of: mode == .copy ? row.title : row.pattern)
    }

    /// Adds the preset of a suggestion to `draft` as a synced line, at the end of the machine's own list.
    package static func addSuggestion(_ row: WorkspaceCopyRow, to draft: inout WorkspaceSettingsDraft) {
        guard let preset = row.preset else { return }
        draft.addRow(preset.path, mode: .sync)
    }

    /// Adds files or folders picked under `root` to `draft` as copied lines, of the machine's own list or of the
    /// shared ones; a folder is written `name/`.
    ///
    /// One picked at the root is written from it, `/Vendor/`: as in `.gitignore`, `Vendor/` would also find every
    /// `vendor` folder deeper down.
    ///
    /// A path the list already shows is left out, a preset synced without a line among them; so is
    /// `.drakkar/workspace/`, which Drakkar brings itself, anything outside `root`, and of the shared lines what
    /// `isMachineOwn` says each machine keeps its own.
    package static func addPicked(
        _ urls: [URL],
        root: URL,
        to draft: inout WorkspaceSettingsDraft,
        shared: Bool = false,
        isMachineOwn: (String) -> Bool = { _ in false }
    ) {
        let base = root.standardizedFileURL.path(percentEncoded: false)
        for url in urls {
            let path = url.standardizedFileURL.path(percentEncoded: false)
            guard path.hasPrefix(base) else { continue }
            let trimmed = String(path.dropFirst(base.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !trimmed.isEmpty else { continue }
            let relative = url.hasDirectoryPath ? trimmed + "/" : trimmed
            let line = trimmed.contains("/") ? relative : "/" + relative
            guard draft.row(relative) == nil, draft.row(line) == nil, !WorkspaceConfig.namesDrakkarFolder(relative),
                !shared || !isMachineOwn(relative)
            else { continue }
            draft.addRow(line, mode: .copy, shared: shared)
        }
    }

    package static func finds(_ match: CopyMatch?) -> Bool {
        switch match {
        case .files, .file, .folder, .unknown: true
        case .notFound, nil: false
        }
    }

    // MARK: - Texts

    /// What the copy list shows after a line: `2 files`, `1 file`, `folder`, `not found`.
    package static func matchText(_ match: CopyMatch?) -> String {
        switch match {
        case .files(let count): plural(count, "file")
        case .folder: "folder"
        case .notFound: "not found"
        case .file, .unknown, nil: ""
        }
    }

    /// What a mode means, on hover over it.
    package static func modeHint(_ mode: CopyMode) -> String {
        switch mode {
        case .copy: "Copied when a workspace or agent copy is made; edits stay there"
        case .sync: "A workspace brings edits back on Merge; agent copies share its files"
        }
    }

    /// Why sync is greyed out for the line `title`: git does not ignore it, or it is a pattern.
    package static func cannotSyncHint(_ title: String) -> String {
        "Add \(title) to .gitignore to sync it"
    }

    /// The tooltip of × on `row`.
    package static func removeHint(_ row: WorkspaceCopyRow) -> String {
        if row.isAsked { return "Don't share it: the agent's request goes" }
        return row.preset == nil
            ? "Stop copying \(row.title)"
            : "Stop syncing \(row.title): new workspaces won't get it unless it's in git"
    }

    /// Whether a line parts the row at `index` of a group's `rows` from the next one: not when the next stands inside
    /// a folder's line above it, so a folder and the lines in it read as one block.
    package static func partsFromNext(_ index: Int, of rows: [WorkspaceCopyRow]) -> Bool {
        let next = index + 1
        return !rows.indices.contains(next) || rows[next].depth == 0
    }

    /// Says what is wrong under a line git sees (``WorkspaceCopyRow/isVisibleToGit``).
    ///
    /// One an agent saved waits for the user; the user's own synced line does not reach new workspaces, a
    /// copied one shows there as uncommitted. A copied pattern counts the files git sees.
    package static func visibleToGitWarning(_ row: WorkspaceCopyRow) -> String {
        guard row.mode == .copy, !WorkspaceCopyList.namesOnePath(row.pattern) else {
            if row.awaitsAllow { return "Waits for you: git sees it" }
            return row.mode == .sync
                ? "Visible to git: new workspaces don’t get it" : "Visible to git: workspaces show it as uncommitted"
        }
        let files = plural(row.visiblePaths.count, "file")
        return row.awaitsAllow
            ? "Waits for you: git sees \(files)" : "\(files) visible to git: uncommitted in workspaces"
    }

    /// Says under a line an agent asked every machine to keep the same that it waits for Allow.
    package static let askedWarning = "Waits for you: the agent asks to share it"
    /// The link after ``askedWarning``.
    package static let allowSharedTitle = "Allow"
    /// The tooltip of Allow under a line an agent asked every machine to keep the same.
    package static let allowSharedHint = "Keeps it the same on every machine: Drakkar starts syncing it"

    /// The link after ``visibleToGitWarning(_:)`` of a project only on this Mac.
    package static let ignoreTitle = "Ignore on this Mac"
    /// The link after ``visibleToGitWarning(_:)`` under a line kept the same on every machine.
    package static let ignoreEverywhereTitle = "Ignore everywhere"
    /// The tooltip of Ignore on this Mac.
    package static let ignoreHint = "Adds it to .git/info/exclude on this Mac; nothing is committed"

    /// The link after ``visibleToGitWarning(_:)`` under a line of one machine, which it hides there: `Ignore on
    /// HardBox`, `Ignore on This Mac`.
    package static func ignoreTitle(on machine: String) -> String {
        "Ignore on \(machine)"
    }

    /// The tooltip of Ignore under `row`: a copied pattern names the files it hides, the first ``ignoreHintNames`` of
    /// them.
    ///
    /// - Parameters:
    ///   - row: The line git sees.
    ///   - machines: The machines it writes on, as a sentence names them: `this Mac`, `This Mac` and `HardBox`.
    ///   - offline: The machines of a shared line it cannot write on now: `Adds it to .git/info/exclude on This Mac,
    ///     not on HardBox, which is offline; nothing is committed`.
    /// - Returns: `Adds it to .git/info/exclude on This Mac and HardBox; nothing is committed`.
    package static func ignoreHint(
        for row: WorkspaceCopyRow,
        on machines: [String] = ["this Mac"],
        offline: [String] = []
    )
        -> String
    {
        var listed = "it"
        if row.mode == .copy, !WorkspaceCopyList.namesOnePath(row.pattern), !row.visiblePaths.isEmpty {
            let paths = row.visiblePaths
            let named = paths.prefix(ignoreHintNames)
            listed =
                paths.count > named.count
                ? named.joined(separator: ", ") + " and \(paths.count - named.count) more"
                : named.dropLast().joined(separator: ", ") + (named.count > 1 ? " and " : "") + (named.last ?? "")
        }
        let verb = offline.count == 1 ? "is" : "are"
        let skipped = offline.isEmpty ? "" : ", not on \(SharedFilesRunner.sentence(offline)), which \(verb) offline"
        let places = SharedFilesRunner.sentence(machines)
        return "Adds \(listed) to .git/info/exclude on \(places)\(skipped); nothing is committed"
    }

    /// How many files the tooltip of Ignore on this Mac names before `and 3 more`.
    package static let ignoreHintNames = 5

    /// The tooltip of Send to: `Sends it from this Mac to dev-1 and nas now`.
    package static func sendHint(from source: String, to targets: [String]) -> String {
        "Sends it from \(source) to \(SharedFilesRunner.sentence(targets)) now"
    }

    /// An item of the menu of a line of a machine's own list: `Send to dev-1`.
    package static func sendToTitle(_ machine: String) -> String {
        "Send to \(machine)"
    }

    /// The last item of Send to several machines.
    package static let sendToAllTitle = "Send to all of them"

    // MARK: - Files on every machine

    /// The head of the files kept the same on every machine.
    package static let sharedGroupTitle = "On every machine"
    /// The caption under it.
    package static let sharedGroupCaption = "Kept the same everywhere: a change on one machine goes to the others."
    /// What the empty group says.
    package static let emptySharedHint =
        "Put here what must match on every machine, such as your skills and notes: a change on one machine goes to "
        + "the others. Right-click a line below and pick Share with all machines, or drag it here."

    /// The head of the files only on the machine picked: `Only on HardBox`.
    package static func ownGroupTitle(_ machine: String) -> String {
        "Only on \(machine)"
    }

    /// The caption under the head of the files only on `machine`, as a sentence names it: who gets them, then where
    /// the list comes from.
    package static func ownGroupCaption(_ machine: String, fromRepository: Bool, copyListFiles: [String]) -> String {
        let lead = "Only \(machine)'s workspaces get these."
        let source = copySource(fromRepository: fromRepository, copyListFiles: copyListFiles)
        return source.isEmpty ? lead : lead + " " + source
    }

    /// What the files on every machine do: the last paragraph of the help under ⓘ beside them.
    package static let sharedHelp =
        "Files on every machine stay the same: a change on one goes to the others by itself, a machine that was off "
        + "gets it once it is back, and a file deleted on one goes to the Trash on the others. Changed on two "
        + "machines while they were apart, a line waits for you to choose. Files only on one machine are never "
        + "compared."

    /// What a shared line says after its name: `syncing to HardBox`, `HardBox offline · will sync`, `changed on this
    /// Mac and HardBox`; `nil` for one in step everywhere.
    package static func syncText(_ status: SharedLineStatus) -> String? {
        func machines(_ names: [String]) -> String {
            names.count == 1 ? names[0] : "\(names.count) machines"
        }
        switch status.state {
        case .conflict(let sides):
            return sides.count == 2
                ? "changed on \(sides[0].name) and \(sides[1].name)" : "changed on \(sides.count) machines"
        case .syncing(let names): return names.isEmpty ? nil : "syncing to \(machines(names))"
        case .failed(let names): return "not synced to \(machines(names))"
        case .inStep: return status.offline.isEmpty ? nil : "\(machines(status.offline)) offline · will sync"
        }
    }

    /// The tooltip of what a shared line says: the machines it names.
    package static func statusHint(of status: SharedLineStatus?) -> String? {
        guard let status else { return nil }
        switch status.state {
        case .conflict(let sides):
            return "Changed on \(SharedFilesRunner.sentence(sides.map(\.name))) since they were last the same"
        case .syncing(let names): return "Syncing to \(SharedFilesRunner.sentence(names))"
        case .failed(let names):
            return "Not synced to \(SharedFilesRunner.sentence(names)): tried again on the next change"
        case .inStep:
            return status.offline.isEmpty
                ? nil : "Offline: \(SharedFilesRunner.sentence(status.offline)). They get the files once they are back"
        }
    }

    /// The tooltip of a shared line's name while it is the same everywhere: `Same on this Mac and HardBox`.
    package static func sameHint(_ machines: [String]) -> String {
        machines.count == 2 ? "Same on \(machines[0]) and \(machines[1])" : "Same on all \(machines.count) machines"
    }

    /// The link after a shared line changed on several machines.
    package static let chooseTitle = "Choose"
    /// The item of a shared line's menu that does the same.
    package static let chooseItemTitle = "Choose…"
    /// The tooltip of Choose.
    package static let chooseHint = "Keeps one version on every machine; the others go to the Trash on their machines"

    /// The title of the question of Choose: `docs/ changed on this Mac and HardBox`.
    package static func chooseQuestionTitle(_ line: String, machines: [String]) -> String {
        "\(line) changed on \(SharedFilesRunner.sentence(machines))"
    }

    /// Its first line.
    package static let chooseQuestionText = "Every machine keeps one version."
    /// Its button.
    package static let keepButtonTitle = "Keep"

    /// The item of a shared line's menu that moves it to the machine's own files.
    package static let keepOwnTitle = "Keep on this machine only"

    /// The tooltip of Keep on this machine only.
    package static func keepOwnHint(_ machine: String) -> String {
        "Moves it to \(machine)'s own files; the other machines stop copying it"
    }

    /// The item of a line of the machine's own files that moves it to the files on every machine.
    package static let shareTitle = "Share with all machines"
    /// The tooltip of Share with all machines.
    package static let shareHint = "Moves it to the files kept the same on every machine"
    /// The tooltip of a suggestion that goes to the files on every machine.
    package static let sharedSuggestionHint = "Adds it as sync, kept the same on every machine"
    /// The tooltip of Add file or folder of the files on every machine.
    package static let addSharedHint = "Pick an untracked file or folder to keep the same on every machine"
    /// What VoiceOver and the scenarios call it.
    package static let addSharedLabel = "Add file or folder on every machine"

    /// What a folder of the machine's own files says it holds of the machine's own: `Includes settings.local.json,
    /// each machine's own`.
    package static func includesOwnNote(_ files: [String]) -> String {
        files.isEmpty
            ? "Includes what each machine keeps its own"
            : "Includes \(SharedFilesRunner.sentence(files)), each machine's own"
    }

    /// The link after it, naming what of the settings folder no machine shares yet, without slashes: `Share skills,
    /// agents and commands with all machines`; past three, `Share skills, agents, commands and 2 more with all
    /// machines`.
    package static func sharePartsLink(_ names: [String]) -> String {
        let shown =
            names.count > sharePartsNamed
            ? names.prefix(sharePartsNamed).joined(separator: ", ")
                + " and \(names.count - sharePartsNamed) more" : SharedFilesRunner.sentence(names)
        return "Share \(shown) with all machines"
    }

    /// How many names the link names before `and N more`.
    private static let sharePartsNamed = 3

    /// The tooltip of the link: `Picks folders and files of .claude/ to keep the same on every machine`.
    package static func sharePartsHint(_ folder: String) -> String {
        "Picks folders and files of \(folder) to keep the same on every machine"
    }

    /// The item of the menu of an agent's settings folder of the machine's own files: it asks which of its folders.
    package static let sharePartsItemTitle = "Share with all machines…"
    /// The tooltip of Share with all machines… of an agent's settings folder.
    package static let sharePartsItemHint = "Picks folders and files of it to keep the same on every machine"
    /// What Share with all machines… says at its right, grey, once everything it offers is shared.
    package static let allPartsSharedNote = "all shared"

    /// What stands under an agent's settings folder of the machine's own files when none of it may be shared, naming
    /// what lies in it: `Nothing to share yet: settings.local.json and worktrees/ stay on each machine.`; the same is
    /// the tooltip of its greyed-out Share with all machines….
    package static func nothingToShareNote(_ names: [String]) -> String {
        switch names.count {
        case 0: "Nothing to share yet."
        case 1: "Nothing to share yet: \(names[0]) stays on each machine."
        default: "Nothing to share yet: \(SharedFilesRunner.sentence(names)) stay on each machine."
        }
    }

    /// What Share with all machines… of an agent's settings folder says at its right, grey, when none of it may be
    /// shared.
    package static let nothingToShareItemNote = "nothing to share"

    /// What Share with all machines says at its right, grey, for what each machine keeps its own.
    package static let machineOwnItemNote = "each machine's own"

    /// Why a line each machine keeps its own is never shared: the tooltip of its name and of its greyed-out Share with
    /// all machines. `settings.local.json is Claude Code's own on each machine: its permissions and paths.`
    ///
    /// - Parameters:
    ///   - own: What of each machine's own the line names.
    ///   - isFolder: True when the line names a folder, which the text ends with `/`.
    ///   - path: The line's path: one deeper than the own part names that part as a folder.
    /// - Returns: The sentence.
    package static func machineOwnHint(_ own: MachineOwnLine, isFolder: Bool, path: String? = nil) -> String {
        switch own {
        case .settingsFolder(let folder):
            return "\(folder.shownPath) holds each machine's own settings and agent copies."
        case .ownPart(let folder, let name):
            // A line deeper than the own part, `.claude/worktrees/x.txt`, lies in a folder of that name.
            let whole = folder.path + "/" + name
            let deeper = path.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "/")) != whole } ?? false
            let shown = isFolder || deeper ? name + "/" : name
            let lead = "\(shown) is \(folder.reader)'s own on each machine"
            return folder.ownNotes[name].map { "\(lead): \($0)." } ?? lead + "."
        case .git:
            return "Git's own folder is each machine's own."
        case .agentCopies(let folder):
            return "\(folder)/ holds the agents' copies, each machine's own."
        }
    }

    /// The title of Share parts of `.claude/`, the folder following in mono.
    package static let sharePartsTitle = "Share parts of"
    /// Its first line.
    package static let sharePartsText = "The whole folder holds each machine's own settings and agent copies."

    /// The line under its choices: `The rest of .claude/ stays each machine's own.`.
    package static func sharePartsNote(_ folder: String) -> String {
        "The rest of \(folder) stays each machine's own."
    }

    /// What a choice says at its right: the machines that have the folder, `on This Mac and HardBox`, or `shared`.
    package static func sharePartWhere(_ part: SharePart) -> String {
        part.isShared ? "shared" : "on \(SharedFilesRunner.sentence(part.machines))"
    }

    /// The tooltip of a folder shared already, ticked and grey.
    package static let sharedPartHint = "Already on every machine: Keep on this machine only in its menu takes it back"

    /// The title of the question of Share with all machines: `docs/ differs on This Mac and HardBox`.
    package static func shareQuestionTitle(_ line: String, machines: [String]) -> String {
        "\(line) differs on \(SharedFilesRunner.sentence(machines))"
    }

    /// Its button.
    package static let shareButtonTitle = "Share"

    /// Its first line.
    package static func shareQuestionText(machines: Int) -> String {
        machines == 2 ? "Sharing keeps one version on both machines." : "Sharing keeps one version on every machine."
    }

    /// The note under the choices of the question of Share and of Choose.
    package static func shareQuestionNote(machines: Int) -> String {
        machines == 2
            ? "The other one goes to the Trash on its machine." : "The others go to the Trash on their machines."
    }

    /// The tooltip of a preset's tag: who reads the file.
    package static func tagHint(_ preset: SyncPreset) -> String {
        "\(preset.reader) reads it"
    }

    /// The tooltip of a suggested preset in the menu of Add file or folder.
    package static let suggestionHint = "Adds it as sync"
    /// The last row of the menu of Add file or folder: the system's open panel.
    package static let chooseFilesTitle = "Choose file or folder…"
    /// The tooltip of Add file or folder.
    package static let addHint = "Pick an untracked file or folder of the project"

    /// What copy and sync do: the help under ⓘ beside the copy list.
    package static let copyHelp = [
        "Copy: made once, edits stay. Sync: edits come back on Merge; agent copies use the original.",
        "Folders are cloned on APFS: no extra space, a big one takes a few seconds.",
    ]

    /// Where the list comes from: the repository's files, or the agents' copy-list files it also reads; empty when
    /// neither.
    package static func copySource(fromRepository: Bool, copyListFiles: [String]) -> String {
        let files = copyListFiles.joined(separator: " or ")
        return fromRepository
            ? "The list comes from the repository: "
                + ([WorkspaceConfig.relativePath] + copyListFiles).joined(separator: " or ") + "."
            : files.isEmpty ? "" : "Also reads \(files) if there is one."
    }
}

/// What the main checkout says about the copy list: which lines may be synced, the presets, what each
/// line finds.
package struct CopyListDisk: Hashable {
    package var facts = CopyListFacts()
    /// What each pattern finds, by the pattern as asked.
    package var matches: [String: CopyMatch] = [:]
    /// Every agent's presets (``AgentRegistry/presets``).
    package var presets: [SyncPreset] = []
    /// The lines a project copies when it names none (``AgentRegistry/defaultCopy``).
    package var defaultCopy: [String] = []
    /// Every agent's folder of settings (``AgentRegistry/settingsFolders``).
    package var settingsFolders: [AgentSettingsFolder] = []
    /// What any machine has as a folder directly in an agent's settings folder, by line: `.claude/skills`.
    package var partFolders: Set<String> = []

    /// The preset a line names, such as `.claude` for `/.claude/`; `nil` for any other line.
    package func preset(named line: String) -> SyncPreset? {
        let path = WorkspaceCopyList.normalizedPath(line)
        return presets.first { $0.path == path }
    }

    /// What a line names directly in an agent's settings folder that may be shared, such as `.claude/agents` for
    /// `.claude/agents/`: tagged with its agent as a preset is; `nil` for any other line.
    package func settingsPart(named line: String) -> SyncPreset? {
        let path = WorkspaceCopyList.normalizedPath(line)
        guard let folder = settingsFolders.first(where: { $0.name(of: path) != nil }) else { return nil }
        let isFolder = partFolders.contains(path) || match(path) == .folder
        return SyncPreset(path: path, agent: folder.agent, reader: folder.reader, isFolder: isFolder)
    }

    /// The agent's settings folder a line names, such as `.claude` for `/.claude/`; `nil` for any other line.
    package func settingsFolder(named line: String) -> AgentSettingsFolder? {
        let path = WorkspaceCopyList.normalizedPath(line)
        return settingsFolders.first { $0.path == path }
    }

    /// What `pattern` finds, asked as written, normalized or as a folder: a line keeps its match when its
    /// mode drops or brings back the `/`.
    package func match(_ pattern: String) -> CopyMatch? {
        let path = WorkspaceCopyList.normalizedPath(pattern)
        return matches[pattern] ?? matches[path] ?? matches[path + "/"]
    }

    /// True when the line `pattern` may be synced: one path git ignores, a preset by its own facts.
    package func canSync(_ pattern: String) -> Bool {
        if let preset = preset(named: pattern) { return facts.preset(preset.path)?.isIgnored == true }
        let path = WorkspaceCopyList.normalizedPath(pattern)
        return WorkspaceCopyList.namesOnePath(pattern)
            && facts.syncable.contains { WorkspaceCopyList.normalizedPath($0) == path }
    }
}

extension CopyRow {
    /// The row that shows the line: its title as the machine that has it names it, a folder with its `/`.
    fileprivate func row(_ disk: CopyListDisk) -> WorkspaceCopyRow {
        // A folder of an agent's settings folder, such as `.claude/skills/`, is tagged with its agent as a preset is.
        let preset = disk.preset(named: path) ?? disk.settingsPart(named: path)
        let match = disk.match(path)
        let normalized = WorkspaceCopyList.normalizedPath(path)
        // Shared from another machine, the folder may not be here yet.
        let isFolder = match == .folder || (match == nil || match == .notFound) && preset?.isFolder == true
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
            visiblePaths: visiblePaths,
            isFolder: isFolder
        )
    }
}
