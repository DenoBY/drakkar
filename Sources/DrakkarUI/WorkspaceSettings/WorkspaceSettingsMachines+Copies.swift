import DrakkarModel
import DrakkarState
import Foundation

/// The machines that lack a line of the copy list, among those that answer.
struct CopyLineAbsence: Hashable {
    /// The machines without it, by their place in the Machine select.
    var machines: [Int]
    /// The machine Send takes it from: the one shown when it has it, else the first that does; `nil` when none
    /// that answers has it.
    var source: Int?
}

/// An item of the menu of Send of a line of the copy list.
struct CopySendChoice: Hashable {
    /// `Send to dev-1`, `Send to all of them`.
    var title: String
    /// The machines it sends to, by their place in the Machine select; empty for a grey item.
    var targets: [Int]
    /// The tooltip: `Sends it from this Mac to dev-1 now`.
    var hint: String?
    /// Why a grey item is grey, at its right: `on every machine`.
    var note: String?

    var isEnabled: Bool { !targets.isEmpty }
}

/// The copy list across the project's machines: what each line finds on each machine, and Send of a line to the
/// machines that lack it.
extension WorkspaceSettingsMachines {
    /// The machines that lack the line `pattern`, by what each machine that answered finds; `nil` when none lacks
    /// it, or nothing tells.
    ///
    /// A machine missing from `found`, offline or not answering, and a line it cannot check, such as a `!` negation,
    /// count as neither having it nor lacking it.
    ///
    /// - Parameters:
    ///   - pattern: The line, as the list keeps it.
    ///   - found: What each machine that answered finds, by its place in the select and by the line as asked.
    ///   - shown: The machine on screen, which Send takes the files from when it has them.
    /// - Returns: The machines without it and the one Send takes it from.
    static func absence(of pattern: String, found: [Int: [String: CopyMatch]], shown: Int?) -> CopyLineAbsence? {
        var missing: [Int] = []
        var having: [Int] = []
        for (index, matches) in found.sorted(by: { $0.key < $1.key }) {
            switch match(pattern, in: matches) {
            case .notFound: missing.append(index)
            case .files, .file, .folder: having.append(index)
            case .unknown, nil: break
            }
        }
        guard !missing.isEmpty else { return nil }
        let source = shown.flatMap { having.contains($0) ? $0 : nil } ?? having.first
        return CopyLineAbsence(machines: missing, source: source)
    }

    /// What `pattern` finds in `matches`, asked as written, normalized or as a folder, as ``CopyListDisk`` reads it.
    static func match(_ pattern: String, in matches: [String: CopyMatch]?) -> CopyMatch? {
        guard let matches else { return nil }
        let path = WorkspaceCopyList.normalizedPath(pattern)
        return matches[pattern] ?? matches[path] ?? matches[path + "/"]
    }

    /// `not on dev-1` beside a line one machine lacks, `not on 2 machines` beside one several lack, by the machines as
    /// a sentence names them; `not on any machine` when none that answers has it.
    static func absenceText(_ absence: CopyLineAbsence, names: [String]) -> String {
        guard absence.source != nil else { return WorkspaceSettingsForm.onNoMachineNote }
        return names.count == 1 ? "not on " + names[0] : WorkspaceSettingsForm.notOnMachines(names.count)
    }

    /// The machines that lack `row`; `nil` for a project on one machine, `.drakkar/workspace/`, and a line every
    /// machine that answers has.
    func absence(of row: WorkspaceCopyRow) -> CopyLineAbsence? {
        guard showsMachines, row.kind == .line else { return nil }
        return Self.absence(of: row.pattern, found: found, shown: selected)
    }

    /// What `row` says of the machines that lack it, `not on dev-1`; `nil` for none.
    func absenceText(of row: WorkspaceCopyRow) -> String? {
        absence(of: row).map { absence in
            Self.absenceText(absence, names: absence.machines.map { machines[$0].inSentence })
        }
    }

    /// The tooltip of `not on 2 machines` beside `row`, `Not on dev-1, nas`; `nil` unless several machines lack it.
    func absenceHint(of row: WorkspaceCopyRow) -> String? {
        guard let absence = absence(of: row), absence.source != nil, absence.machines.count > 1 else { return nil }
        return WorkspaceSettingsForm.notOnHint(absence.machines.map { machines[$0].inSentence })
    }

    /// The items of the menu of Send of `row`, from Send beside it or a right click on it: one per machine that lacks
    /// it, then, for several, one to all of them; a single grey item saying why when it has nothing to send, `on
    /// every machine` or `not on any machine`. `nil` without a menu: a project on one machine, `.drakkar/workspace/`,
    /// and a line nothing tells about on some machine, offline, not read yet or one it cannot check.
    func sendChoices(of row: WorkspaceCopyRow) -> [CopySendChoice]? {
        guard showsMachines, row.kind == .line else { return nil }
        let lacking = absence(of: row)
        if lacking == nil, !hasEverywhere(row) { return nil }
        guard let absence = lacking, let source = absence.source else {
            let others = machines.indices.filter { $0 != selected }
            let title =
                others.count == 1
                ? WorkspaceSettingsForm.sendToTitle(machines[others[0]].name) : WorkspaceSettingsForm.sendTitle
            let why =
                lacking == nil ? WorkspaceSettingsForm.onEveryMachineNote : WorkspaceSettingsForm.onNoMachineNote
            return [CopySendChoice(title: title, targets: [], hint: nil, note: why)]
        }
        let from = machines[source].inSentence
        var choices = absence.machines.map { index in
            CopySendChoice(
                title: WorkspaceSettingsForm.sendToTitle(machines[index].name),
                targets: [index],
                hint: WorkspaceSettingsForm.sendHint(from: from, to: [machines[index].inSentence])
            )
        }
        if absence.machines.count > 1 {
            let names = absence.machines.map { machines[$0].inSentence }
            choices.append(
                CopySendChoice(
                    title: WorkspaceSettingsForm.sendToAllTitle,
                    targets: absence.machines,
                    hint: WorkspaceSettingsForm.sendHint(from: from, to: names)
                )
            )
        }
        return choices
    }

    /// Whether every machine of the project answered that it has `row`.
    private func hasEverywhere(_ row: WorkspaceCopyRow) -> Bool {
        machines.indices.allSatisfy { index in
            switch Self.match(row.pattern, in: found[index]) {
            case .files, .file, .folder: true
            case .notFound, .unknown, nil: false
            }
        }
    }

    /// What `row` finds, its label: on a project on several machines never `not found`, which `not on dev-1` says
    /// better; what the machine Send takes it from finds when the one shown lacks it.
    func meta(of row: WorkspaceCopyRow) -> String {
        let notFound = WorkspaceSettingsForm.matchText(.notFound)
        guard showsMachines, row.meta == notFound || row.meta.isEmpty, row.kind == .line, row.preset == nil else {
            return row.meta
        }
        guard let source = absence(of: row)?.source else { return row.meta == notFound ? "" : row.meta }
        return WorkspaceSettingsForm.matchText(Self.match(row.pattern, in: found[source]))
    }

    /// Waits for what the card first shows: the projects of the machine shown, then what their lines find on every
    /// machine.
    func firstRead() async {
        await selection.firstRead()
        await readCopyPresence()
    }

    /// Reads what the lines find again once the lines or the entry shown changed; an edit of a command reads nothing.
    func copyListChanged() {
        guard showsMachines, presenceKey != currentPresenceKey else { return }
        Task { await readCopyPresence() }
    }

    /// The entry shown and its lines, shown or not, as ``found`` is read for them.
    private var currentPresenceKey: [String] {
        [selection.shownName ?? ""] + form.copyLines
    }

    /// Reads what the lines of the copy list and the presets find on every machine that answers, and gives the
    /// forms of the entry shown what any machine has (``WorkspaceSettingsForm/elsewhere``); a project on one machine
    /// reads nothing.
    func readCopyPresence() async {
        guard showsMachines else { return }
        presenceReads += 1
        let read = presenceReads
        presenceKey = currentPresenceKey
        let patterns = Array(presenceKey.dropFirst()) + form.disk.presets.map(\.path)
        let isFromRepository = form.isFromRepository
        // Each machine is asked at once; a slow one does not hold the others back.
        let reads = machines.indices.compactMap { index -> (Int, Task<MachineCopyPresence, Never>)? in
            guard isReachable(machines[index].name), let store = store(on: index) else { return nil }
            return (index, Task { await MachineCopyPresence.read(patterns, on: store, isFromRepository) })
        }
        var found: [Int: [String: CopyMatch]] = [:]
        var answered: [MachineCopyPresence] = []
        for (index, task) in reads {
            let machine = await task.value
            // A machine that could not be asked finds nothing: it tells nothing either.
            guard !machine.matches.isEmpty else { continue }
            found[index] = machine.matches
            answered.append(machine)
        }
        // Re-check after await: a later read, for lines added meanwhile or another project, has the last word; one
        // not started yet still makes this one stale.
        guard read == presenceReads, presenceKey == currentPresenceKey else { return }
        self.found = found
        presence = CopyListPresence.union(
            found: answered.map(\.matches),
            facts: answered.map(\.facts),
            carries: answered.map(\.carriesDrakkarFolder)
        )
        form.elsewhere = presence
    }

    /// Send of `row`: the files go at once from the machine that has them to the machines of `picked` that answer and
    /// lack them, every such machine when `nil`, where files differ once the user says Replace; the line goes
    /// once they are there.
    func send(_ row: WorkspaceCopyRow, to picked: [Int]? = nil) async {
        guard let absence = absence(of: row), let from = absence.source, let source = end(on: from) else { return }
        let lacking = absence.machines.filter { picked?.contains($0) ?? true }
        let targets = lacking.compactMap(end(on:))
        guard !targets.isEmpty else { return }
        // The notice is the project's tab's: Show on <machine> opens the place there.
        let store = machines[selected ?? from].store.tabStore
        let path = WorkspaceCopyList.normalizedPath(row.pattern)
        let sent: FileSendSource
        if WorkspaceCopyList.namesOnePath(row.pattern) {
            let isFolder = Self.match(row.pattern, in: found[from]) == .folder
            sent = FileSendSource(item: FileSendItem(path: path, isFolder: isFolder), from: source)
        } else {
            let paths: [String]
            do {
                paths = try await source.store?.copyPatternPaths(row.pattern) ?? []
            } catch {
                let item = FileSendItem(path: path, isFolder: false)
                let machines = targets.map(\.machine)
                sender.tell(failedReading: item, on: source.machine, to: machines, error, notifying: store)
                return
            }
            // Nothing there any more: the line says so once read again.
            guard !paths.isEmpty else { return await readCopyPresence() }
            sent = FileSendSource(item: FileSendItem(path: path, isFolder: false), paths: paths, from: source)
        }
        await sender.send(sent, to: targets, notifying: store)
        await readCopyPresence()
    }

    /// Answers the question of Send on screen; the lines are read again once it is answered.
    func answerSend(_ request: FileSendRequest, _ confirmed: Bool) async {
        await sender.answer(request, confirmed)
        await readCopyPresence()
    }

    /// The copy of the entry shown on the machine at `index`, as Send goes from it or to it.
    private func end(on index: Int) -> FileSendEnd? {
        guard let store = store(on: index) else { return nil }
        let machine = machines[index]
        let place = machine.store
        let target = FileSendTarget(
            hostId: place.place.hostId,
            name: machine.name,
            isThisMac: machine.isThisMac,
            isReachable: isReachable(machine.name)
        )
        return FileSendEnd(
            machine: target,
            store: store,
            root: store.project.root,
            placePrefix: Self.prefix(of: store.project.root, in: place.project.root)
        )
    }

    /// The path of `root` inside `place` with a `/` at its end, `api/`; empty for the place itself or a folder
    /// outside it.
    static func prefix(of root: URL, in place: URL) -> String {
        let inner = root.standardizedFileURL.path(percentEncoded: false)
        var outer = place.standardizedFileURL.path(percentEncoded: false)
        if !outer.hasSuffix("/") { outer += "/" }
        guard inner.hasPrefix(outer) else { return "" }
        let path = WorkspaceCopyList.normalizedPath(String(inner.dropFirst(outer.count)))
        return path.isEmpty ? "" : path + "/"
    }
}

/// What one machine has of the copy list of the entry shown.
private struct MachineCopyPresence {
    /// What the lines and the presets find there, by the line as asked.
    var matches: [String: CopyMatch]
    var facts: CopyListFacts
    /// True when the machine brings `.drakkar/workspace/` into its copies.
    var carriesDrakkarFolder: Bool

    /// Reads `patterns`, the presets and `.drakkar/workspace/` on the machine of `store`.
    ///
    /// - Parameters:
    ///   - patterns: The lines and the presets, as asked.
    ///   - store: The entry shown, on the machine.
    ///   - isFromRepository: True when the settings shown come from the project's file; the machine's own file says
    ///     so for it when it has one.
    /// - Returns: What the machine has.
    static func read(_ patterns: [String], on store: ProjectStore, _ isFromRepository: Bool) async
        -> MachineCopyPresence
    {
        // At once: each is a call to the machine.
        async let asked = store.copyMatches(patterns)
        async let presets = store.copyListFacts(for: [])
        async let drakkarFolder = store.drakkarFolder()
        let (matches, facts, folder) = await (asked, presets, drakkarFolder)
        let sharing = folder.hasConfig ? await store.workspaceFileSharing() : .committed
        return MachineCopyPresence(
            matches: matches,
            facts: facts,
            carriesDrakkarFolder: WorkspaceSettingsForm.carries(
                folder,
                isFromRepository: isFromRepository || folder.hasConfig,
                sharing: sharing
            )
        )
    }
}
