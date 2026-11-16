import DrakkarModel
import DrakkarState
import Foundation

/// An item of the menu of Send of a line of a machine's own list: a one-off send to another machine, unchecked.
struct CopySendChoice: Hashable {
    /// `Send to dev-1`, `Send to all of them`.
    var title: String
    /// The machines it sends to, by their place in the Machine select.
    var targets: [Int]
    /// The tooltip: `Sends it from this Mac to dev-1 now`.
    var hint: String?
}

/// A machine's version of a line about to be shared, as the question of Share with all machines offers it.
struct ShareVersion: Hashable {
    /// The machine, as ``SharedFilesMachine/id`` names it.
    var machine: String
    /// `This Mac`, `HardBox`.
    var name: String
    var modified: Date?
}

/// The question of Share with all machines of a line whose versions differ: which one every machine keeps.
struct ShareQuestion: Identifiable {
    let id = UUID()
    var row: WorkspaceCopyRow
    /// One per machine that has the line, in the order of the Machine select.
    var versions: [ShareVersion]
}

/// The copy list across the project's machines: where each shared line stands (``SharedFilesRunner``), Choose of a
/// line changed on several machines, Share with all machines with its question, and a one-off Send of a line of a
/// machine's own list.
extension WorkspaceSettingsMachines {
    /// The store of the project's tab whose settings hold the shared lines the runner syncs.
    var syncTab: ProjectStore? {
        machines.first?.store
    }

    /// The runner that keeps the shared lines the same on every machine.
    private var runner: SharedFilesRunner? {
        syncTab?.app?.sharedFiles
    }

    /// Where the shared `row` stands; `nil` on one machine, for a line of a machine's own list, a line not saved as
    /// shared yet, and one of a repository of a folder of several, which the runner leaves alone.
    func syncStatus(of row: WorkspaceCopyRow) -> SharedLineStatus? {
        let saved =
            row.kind == .scripts ? form.snapshot.shared.drakkarFolder : form.snapshot.shared.contains(row.pattern)
        guard showsMachines, row.isShared, !isMember, saved, let tab = syncTab, let runner else { return nil }
        return runner.status(of: row.pattern, in: tab)
    }

    /// True when the card shows a repository of a folder of several.
    private var isMember: Bool {
        if case .member = form.place { true } else { false }
    }

    /// What `row` says after its name: `syncing to HardBox`, `HardBox offline · will sync`, `changed on this Mac and
    /// HardBox`; `nil` for a line in step everywhere.
    func statusText(of row: WorkspaceCopyRow) -> String? {
        syncStatus(of: row).flatMap(WorkspaceSettingsForm.syncText)
    }

    /// The tooltip of a shared line's name: `Same on this Mac and HardBox` while it is in step everywhere.
    func sameHint(of row: WorkspaceCopyRow) -> String? {
        guard let status = syncStatus(of: row), status.state == .inStep, status.offline.isEmpty else { return nil }
        return WorkspaceSettingsForm.sameHint(machines.map(\.inSentence))
    }

    /// The versions Choose offers for `row`, changed on several machines; empty for none.
    func conflictSides(of row: WorkspaceCopyRow) -> [SharedFilesSide] {
        guard case .conflict(let sides)? = syncStatus(of: row)?.state else { return [] }
        return sides
    }

    /// Choose: the version of `side` goes to the other machines; theirs goes to the Trash there.
    func choose(_ side: SharedFilesSide, for row: WorkspaceCopyRow) {
        guard let tab = syncTab else { return }
        runner?.choose(row.pattern, of: tab, on: side.machine)
    }

    /// The question of Share with all machines of `row`, when the machines that answer hold different versions of
    /// it; `nil` when they hold one version, or one at most has it: the line is shared at once.
    func readShareQuestion(of row: WorkspaceCopyRow) async -> ShareQuestion? {
        guard showsMachines, let tab = syncTab else { return nil }
        let ends = syncMachines(of: tab)
        let found = await SharedFilesRunner.versions(of: row.pattern, on: ends)
        let held = ends.compactMap { end in
            found[end.id].flatMap { $0.version.isEmpty ? nil : (end, $0) }
        }
        guard Set(held.map(\.1.version)).count > 1 else { return nil }
        return ShareQuestion(
            row: row,
            versions: held.map { end, read in ShareVersion(machine: end.id, name: end.name, modified: read.modified) }
        )
    }

    /// Share with all machines of `row`, or a drop on the files on every machine: a line whose versions differ on the
    /// machines asks which one stays (``pendingShare``); one the same everywhere, or on one machine only, goes at once.
    func askToShare(_ row: WorkspaceCopyRow) {
        guard form.canMove(row), !row.isShared else { return }
        let form = form
        Task {
            let question = await readShareQuestion(of: row)
            // Re-check after await: the card may show another machine or project now.
            guard self.form === form else { return }
            if let question { pendingShare = question } else { form.move(row, shared: true) }
        }
    }

    /// Share with all machines once the question is answered: `version` is the one every machine keeps.
    func share(_ row: WorkspaceCopyRow, keeping version: ShareVersion) {
        form.move(row, shared: true)
        chosenVersions[WorkspaceCopyList.normalizedPath(row.pattern)] = version.machine
    }

    /// The machines of the card as the runner names them; one it does not know is left out, as a version picked there
    /// could not reach it.
    private func syncMachines(of tab: ProjectStore) -> [SharedFilesMachine] {
        let known = runner?.machines(of: tab) ?? []
        return machines.indices.compactMap { index in
            guard let store = store(on: index) else { return nil }
            let machine = machines[index]
            guard let id = known.first(where: { $0.store === machine.store })?.id else { return nil }
            return SharedFilesMachine(
                id: id,
                name: machine.name,
                isThisMac: machine.isThisMac,
                store: store,
                isReachable: isReachable(machine.name)
            )
        }
    }

    /// Hands the versions the user kept on Share to the runner, once the shared lines are saved.
    func applyChosenVersions() {
        guard let tab = syncTab, let runner else { return }
        for (line, machine) in chosenVersions { runner.choose(line, of: tab, on: machine) }
        chosenVersions = [:]
    }

    /// The items of the menu of a line of the machine's own list on several machines: Send to each other machine
    /// that answers, then to all of them; `nil` on one machine and for a shared line.
    func sendChoices(of row: WorkspaceCopyRow) -> [CopySendChoice]? {
        guard showsMachines, !row.isShared, row.kind == .line, let selected else { return nil }
        let others = machines.indices.filter { $0 != selected && isReachable(machines[$0].name) }
        let from = machines[selected].inSentence
        var choices = others.map { index in
            CopySendChoice(
                title: WorkspaceSettingsForm.sendToTitle(machines[index].name),
                targets: [index],
                hint: WorkspaceSettingsForm.sendHint(from: from, to: [machines[index].inSentence])
            )
        }
        if others.count > 1 {
            choices.append(
                CopySendChoice(
                    title: WorkspaceSettingsForm.sendToAllTitle,
                    targets: others,
                    hint: WorkspaceSettingsForm.sendHint(from: from, to: others.map { machines[$0].inSentence })
                )
            )
        }
        return choices
    }

    /// Send of a line of the machine's own list: its files go from the machine shown to each of `targets` at once,
    /// where files differ once the user says Replace.
    func send(_ row: WorkspaceCopyRow, to targets: [Int]) async {
        guard let from = selected, let source = end(on: from) else { return }
        let ends = targets.compactMap(end(on:))
        guard !ends.isEmpty else { return }
        // The notice is the project's tab's: Show on <machine> opens the place there.
        let store = machines[from].store.tabStore
        let path = WorkspaceCopyList.normalizedPath(row.pattern)
        let sent: FileSendSource
        if WorkspaceCopyList.namesOnePath(row.pattern) {
            sent = FileSendSource(item: FileSendItem(path: path, isFolder: row.title.hasSuffix("/")), from: source)
        } else {
            let paths: [String]
            do {
                paths = try await source.store?.copyPatternPaths(row.pattern) ?? []
            } catch {
                let item = FileSendItem(path: path, isFolder: false)
                sender.tell(failedReading: item, on: source.machine, to: ends.map(\.machine), error, notifying: store)
                return
            }
            guard !paths.isEmpty else { return }
            sent = FileSendSource(item: FileSendItem(path: path, isFolder: false), paths: paths, from: source)
        }
        await sender.send(sent, to: ends, notifying: store)
    }

    /// Answers the question of Send on screen.
    func answerSend(_ request: FileSendRequest, _ confirmed: Bool) async {
        await sender.answer(request, confirmed)
    }

    /// Waits for what the card first shows: the projects of the machine shown.
    func firstRead() async {
        await selection.firstRead()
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
