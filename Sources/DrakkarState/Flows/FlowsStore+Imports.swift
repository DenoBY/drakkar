import DrakkarModel
import DrakkarServices
import Foundation

/// A plugin line taken out of a flow while its Undo is offered.
package struct FlowPluginRemoval: Sendable, Hashable {
    package var line: FlowRemovedLine
    /// The plugin the line loaded, whose copy goes once the Undo is no longer offered; `nil` for
    /// a line that was no plugin.
    package var plugin: String?
}

/// Import (a plugin from a folder or git, agents and skills of the agent's home folder) and Export.
extension FlowsStore {
    /// The status of every plugin line of `flow`, by line id.
    package func pluginStatuses(of flow: Flow) -> [String: FlowPluginStatus] {
        FlowsPage.pluginStatuses(
            of: flow,
            imported: importedPlugins,
            unreadable: unreadablePlugins,
            ownPlugin: dialect.flowPlugin
        )
    }

    /// The imported plugins `flow` links into its projects next to its own.
    func pluginLinks(of flow: Flow) -> [FlowPluginLink] {
        FlowsPage.pluginLinks(of: flow, imported: importedPlugins, ownPlugin: dialect.flowPlugin)
    }

    // MARK: - Plugins

    /// Copies the plugin in `folder` aside for the user to look at.
    ///
    /// - Throws: `FlowPluginError`.
    package func stagePlugin(folder: URL) async throws(FlowPluginError) -> FlowPluginStage {
        try await importer().stage(folder: folder)
    }

    /// Clones the plugin at `source` (a URL or `owner/repo`) aside for the user to look at.
    ///
    /// - Throws: `FlowPluginError`.
    package func stagePlugin(git source: String) async throws(FlowPluginError) -> FlowPluginStage {
        try await importer().stage(git: source)
    }

    /// Drops a staged plugin the user did not add.
    package func discardPlugin(_ stage: FlowPluginStage) async {
        await imports?.discard(stage)
    }

    /// Puts a staged plugin in place and adds it to `flow` under Also loads.
    ///
    /// - Parameters:
    ///   - stage: The plugin as shown.
    ///   - flow: The flow's slug.
    ///   - allowing: The user allowed what it runs, as shown.
    /// - Throws: `FlowPluginError` (`nameClash` when another plugin of the flow has its name),
    ///   `FlowStoreError`.
    package func addPlugin(_ stage: FlowPluginStage, to flow: String, allowing: Bool) async throws {
        guard let target = self.flow(flow) else { throw FlowStoreError.noSuchFlow(flow) }
        let line = try FlowsPage.pluginLine(for: stage, in: target, imported: importedPlugins, reserved: reservedNames)
        _ = try await importer().commit(stage, allowing: allowing)
        await reloadImports()
        if let line {
            try await saveLine(line, in: flow, approvedByUser: true)
        }
    }

    /// Clones the plugin `slug` again from its repository and puts the new version in place.
    ///
    /// A version that runs something other than what the user allowed waits for Allow.
    ///
    /// - Throws: `FlowPluginError`.
    package func updatePlugin(_ slug: String) async throws(FlowPluginError) {
        let imports = try importer()
        let stage = try await imports.stageUpdate(of: slug)
        do {
            _ = try await imports.commit(stage, allowing: false)
        } catch {
            await imports.discard(stage)
            throw error
        }
        await reloadImports()
    }

    /// Copies the imported plugin `slug` again with what its links out lead to, for its Allow
    /// question; committing that stage, as an import does, allows it.
    ///
    /// - Throws: `FlowPluginError`.
    package func stageCopy(of slug: String) async throws(FlowPluginError) -> FlowPluginStage {
        try await importer().stageCopy(of: slug)
    }

    /// Allows what the imported plugin runs, if it still runs what `shown` showed.
    ///
    /// - Throws: `FlowPluginError.changedSince` when it changed since.
    package func allowPlugin(_ shown: ImportedFlowPlugin) async throws(FlowPluginError) {
        guard let key = shown.allowKey else { return }
        try await importer().allow(shown.slug, as: key)
        await reloadImports()
    }

    /// Removes plugin line `id` from `flow`; the plugin's record and copy stay until
    /// ``finishRemoval(_:)``, so Undo brings the plugin back as it was.
    ///
    /// - Returns: What ``undoRemoval(_:)`` brings back and ``finishRemoval(_:)`` finishes, once the
    ///   Undo is no longer offered.
    /// - Throws: `FlowStoreError`.
    @discardableResult
    package func removePlugin(line id: String, in flow: String) async throws(FlowStoreError) -> FlowPluginRemoval {
        var plugin: String?
        if case .plugin(let slug) = self.flow(flow)?.line(id)?.kind {
            plugin = slug
        }
        return FlowPluginRemoval(line: try await deleteLine(id, in: flow), plugin: plugin)
    }

    /// Deletes the plugin's copy of a removed plugin line when no flow loads it any more.
    package func finishRemoval(_ removal: FlowPluginRemoval) async {
        guard let slug = removal.plugin, let imports, !isUsed(slug) else { return }
        await imports.remove(slug)
        await reloadImports()
    }

    /// Forgets the imported plugins no flow loads, with their copies.
    ///
    /// Such is a removal whose Undo was still offered when the app quit. Only once every flow file
    /// read, as a line that did not may load one.
    func removeUnusedImports() async {
        guard let imports, issues.isEmpty else { return }
        let unused = importedPlugins.map(\.slug).filter { !isUsed($0) }
        guard !unused.isEmpty else { return }
        for slug in unused { await imports.remove(slug) }
        await reloadImports()
    }

    private func isUsed(_ slug: String) -> Bool {
        flows.contains { flow in
            flow.lines.contains { line in
                if case .plugin(let name) = line.kind { return name == slug }
                return false
            }
        }
    }

    /// The user's Undo of a removed plugin line: the line comes back at its place, with the
    /// plugin's record and copy it kept.
    ///
    /// - Throws: `FlowStoreError`.
    package func undoRemoval(_ removal: FlowPluginRemoval) async throws(FlowStoreError) {
        try await restoreLine(removal.line)
        await reloadImports()
    }

    /// Reads the imported plugins again and links them into the projects anew.
    func reloadImports() async {
        if await rereadImports() { scheduleSync() }
    }

    /// Reads the imported plugins again, each copy as it is on disk now: one an agent changed in place since its
    /// Allow no longer loads.
    ///
    /// - Returns: Whether what projects load changed.
    func rereadImports() async -> Bool {
        guard let imports else { return false }
        let read = await imports.imported()
        if read.unreadable != unreadablePlugins {
            unreadablePlugins = read.unreadable
        }
        guard read.readable != importedPlugins else { return false }
        importedPlugins = read.readable
        return true
    }

    /// What the plugin copy `folder` holds, `nil` when it can't be read.
    package func contents(ofCopy folder: URL) async -> FlowPluginContents? {
        await imports?.contents(ofCopy: folder)
    }

    /// The file `entry` comes from in the plugin copy `folder`; `nil` when it is not found.
    package func file(of entry: FlowPluginEntry, in folder: URL) async -> FlowPluginEntryFile? {
        let part: FlowPluginPart =
            switch entry.kind {
            case .skill: .skill
            case .role: .agent
            case .hook: .hooks
            }
        guard let file = await imports?.file(of: part, named: entry.name, in: folder) else { return nil }
        let problem = FlowsPage.unreadable(file.data)
        return FlowPluginEntryFile(
            path: file.path,
            text: problem == nil ? String(data: file.data, encoding: .utf8) : nil,
            unreadable: problem
        )
    }

    // MARK: - Agent's home folder

    /// The agents, skills and commands of the agent's home folder; nothing there is written.
    package func homeItems() async -> [AgentHomeItem] {
        await imports?.homeItems() ?? []
    }

    /// Copies `items` into `flow` as roles and skills, a skill with its whole folder, with file names
    /// not yet taken there.
    ///
    /// - Throws: `FlowStoreError`; lines before the failing one stay added.
    package func add(_ items: [AgentHomeItem], to flow: String) async throws(FlowStoreError) {
        guard let target = self.flow(flow) else { throw .noSuchFlow(flow) }
        for line in FlowsPage.lines(from: items, in: target, reserved: reservedNames) {
            // The pick allows what the agent only reads. The sheet does not show what a skill runs (an
            // executable file, a command it runs as it loads), so such a skill waits for Allow on its line.
            let runs = line.needsApproval(loading: loading)
            try await saveLine(line, in: flow, approvedByUser: !runs, changedBy: runs ? .imported : nil)
        }
    }

    // MARK: - Export

    /// Writes `flow` as a standalone plugin of the agent into the new folder `folder`.
    ///
    /// Lines waiting for Allow are left out, as Drakkar does not run them either.
    ///
    /// - Throws: `FlowPluginError`.
    package func export(_ flow: String, to folder: URL) async throws(FlowPluginError) {
        guard let source = self.flow(flow) else { throw .writeFailed(flow) }
        try await importer().export(runnable(source), imported: importedPlugins, label: .flow(source), to: folder)
    }

    /// Writes set `id` of `flow` as a standalone plugin of the agent named after the set into the new
    /// folder `folder`.
    ///
    /// The set's switch does not matter: its lines that are on and not waiting for Allow go in. Roles
    /// outside the set that its checks hand work to are named in the README.
    ///
    /// - Throws: `FlowPluginError`.
    package func export(set id: String, in flow: String, to folder: URL) async throws(FlowPluginError) {
        guard let source = self.flow(flow), let set = source.set(id),
            let part = withoutWaiting(source).part(ofSet: id)
        else { throw .writeFailed(id) }
        try await importer().export(part, imported: importedPlugins, label: .set(set, of: source), to: folder)
    }

    private func importer() throws(FlowPluginError) -> any FlowPluginImports {
        guard let imports else { throw .writeFailed("imports are off") }
        return imports
    }
}
