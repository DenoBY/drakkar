/// Ignore under a line git sees: on a project on several machines a shared line is hidden from git on every machine
/// that answers, a line of a machine's own list on that machine; on one machine, on it.
///
/// A machine that does not answer is left out and its tooltip says so: Drakkar queues no write for a machine offline.
extension WorkspaceSettingsMachines {
    /// The link: `Ignore everywhere` under a shared line, `Ignore on HardBox` under one of the machine shown,
    /// `Ignore on this Mac` for a project only on this Mac.
    package func ignoreTitle(for row: WorkspaceCopyRow) -> String {
        guard let machine else { return WorkspaceSettingsForm.ignoreTitle }
        if showsMachines {
            return row.isShared
                ? WorkspaceSettingsForm.ignoreEverywhereTitle : WorkspaceSettingsForm.ignoreTitle(on: machine.name)
        }
        return machine.isThisMac
            ? WorkspaceSettingsForm.ignoreTitle : WorkspaceSettingsForm.ignoreTitle(on: machine.name)
    }

    /// The link's tooltip, naming the machines it writes on and those of a shared line it cannot reach now.
    package func ignoreHint(for row: WorkspaceCopyRow) -> String {
        guard let machine else { return WorkspaceSettingsForm.ignoreHint(for: row) }
        guard showsMachines else { return WorkspaceSettingsForm.ignoreHint(for: row, on: [machine.inSentence]) }
        guard row.isShared else { return WorkspaceSettingsForm.ignoreHint(for: row, on: [machine.name]) }
        let targets = ignoreTargets
        return WorkspaceSettingsForm.ignoreHint(
            for: row,
            on: targets.reached.map { machines[$0].name },
            offline: targets.offline.map { machines[$0].name }
        )
    }

    /// Ignore under `row`: on the machine shown, whose list then reads its facts again, and for a shared line on every
    /// other machine that answers, by the files git sees there.
    package func ignore(_ row: WorkspaceCopyRow) async {
        guard row.isVisibleToGit else { return }
        let shown = form
        let others =
            showsMachines && row.isShared ? ignoreTargets.reached.filter { $0 != selected }.compactMap(store(on:)) : []
        await shown.ignore(row)
        for store in others {
            await store.settings.ignoreSharedLine(row.pattern, mode: row.mode)
        }
    }

    /// The machines a shared line is hidden on, by their place in the Machine select: those that answer, the one
    /// shown among them, and those that do not.
    private var ignoreTargets: (reached: [Int], offline: [Int]) {
        let reached = machines.indices.filter { $0 == selected || isReachable(machines[$0].name) }
        return (reached, machines.indices.filter { !reached.contains($0) })
    }
}
