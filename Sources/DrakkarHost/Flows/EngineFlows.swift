import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The flows of a machine's agents.
///
/// The copy of the Mac's flows the engine keeps (`flows.sync`), the plugins built from it (`flows.plugins`), their
/// Always rules at a session's start, and the changes the agents ask for, which wait for a client of the Mac
/// (`flows.proposals`). All of it works with no client connected.
///
/// It lives on its engine's actor: what reads or changes it takes that engine.
final class EngineFlows {
    /// The copy of the Mac's flows and settings, and the changes the agents asked for.
    private var kept: FlowsKeeper
    var copy: FlowsCopy? { kept.copy }
    var macSettings: MacAgentSettings? { kept.macSettings }
    /// Builds the plugins; `nil` for an engine that builds none.
    private let builder: FlowPluginBuilder?
    /// The projects the engine keeps linked, by their normalized path: those laid out on it and those clients named.
    private var roots: [String: URL] = [:]
    /// The last pass, which the next waits for: passes write the same folders.
    private var pass: Task<Set<String>, Never>?
    /// A title lowercased and folded to Latin, for the id of a line or set a flow tool adds (`FlowToolAnswers.fold`).
    let fold: @Sendable (String) -> String

    init(kept: FlowsKeeper, builder: FlowPluginBuilder?, fold: @escaping @Sendable (String) -> String) {
        self.kept = kept
        self.builder = builder
        self.fold = fold
    }

    func keep(_ settings: MacAgentSettings) -> Bool {
        kept.keep(settings)
    }

    // MARK: - Calls

    /// Answers `flows.*` on the engine, so a change of the copy or of the proposals and its event take their places in
    /// one step.
    func answer(
        _ id: RequestID,
        _ method: String,
        _ message: [UInt8],
        on connection: FrameConnection,
        of engine: isolated some FlowsEngine
    ) {
        do throws(RPCErrorObject) {
            switch method {
            case RPCMethod.flowsSync.name:
                let copy = try RPCCoding.decode(RPCRequest<FlowsCopy>.self, from: message).params
                let changed = copy != kept.copy
                kept.keep(copy)
                if changed {
                    engine.publish(.flowsSynced(version: copy.version), key: "")
                    linkPlugins(of: nil, on: engine)
                }
                engine.reply(id, Empty(), on: connection)
            case RPCMethod.flowsPlugins.name:
                let params = try RPCCoding.decode(RPCRequest<FlowPluginsParams>.self, from: message).params
                // swiftlint:disable:next unowned_task - the call's own work
                Task {
                    let folders = await engine.flows.pluginFolders(of: params.roots, on: engine)
                    engine.reply(id, folders, on: connection)
                }
            case RPCMethod.flowsProposals.name:
                engine.reply(id, kept.proposals, on: connection)
            case RPCMethod.flowsProposalsTake.name:
                let params = try RPCCoding.decode(RPCRequest<FlowProposalsTakeParams>.self, from: message).params
                // A repeat finds them gone: taking twice changes nothing.
                forget(kept.take(Set(params.ids)), on: engine)
                engine.reply(id, Empty(), on: connection)
            default:
                throw RPCErrorObject(code: RPCErrorObject.methodNotFound, message: method)
            }
        } catch {
            engine.send(RPCFailure(id: id, error: error), on: connection)
        }
    }

    /// The state of the `flows` topic.
    var snapshot: JSONValue {
        let state = FlowsTopicSnapshot(version: kept.copy?.version, proposals: kept.proposals)
        return (try? JSONValue(encoding: state)) ?? .null
    }

    // MARK: - Proposals

    /// Keeps a change of the flows the agent in the pane `agentID` asks for until a client of the Mac takes it.
    ///
    /// Every client is told: the Mac applies it as its own agent's change, so what runs something waits for Allow
    /// there. Nothing changes in the engine's copy meanwhile. The entry point of the agents' flow tools.
    func propose(
        _ change: FlowProposalChange,
        by agent: AgentKind,
        agentID: String?,
        on engine: isolated some FlowsEngine
    ) -> FlowProposal {
        let proposal = FlowProposal(
            agent: agent,
            agentID: agentID,
            workspace: agentID.flatMap(engine.places.workspace(of:)),
            at: Timestamp(Date()),
            change: change
        )
        forget(kept.keep(proposal), on: engine)
        engine.publish(.flowProposed(proposal), key: proposal.id.uuidString.lowercased())
        engine.post(
            HostNotice(
                at: proposal.at,
                kind: .approval,
                subject: Self.noticeSubject(of: proposal.id),
                agent: agent,
                agentID: agentID,
                folder: proposal.workspace?.folder
            )
        )
        return proposal
    }

    /// Tells the clients that `proposals` no longer wait, and takes down their notices.
    private func forget(_ proposals: [FlowProposal], on engine: isolated some FlowsEngine) {
        guard !proposals.isEmpty else { return }
        for proposal in proposals { engine.dismissNotice(subject: Self.noticeSubject(of: proposal.id)) }
        engine.publish(.flowProposalsTaken(FlowProposalsTakeParams(ids: proposals.map(\.id))), key: "")
    }

    /// The subject of the notice of the proposal `id`.
    private static func noticeSubject(of id: UUID) -> String {
        "flowProposal:\(id.uuidString.lowercased())"
    }

    // MARK: - Rules and checks

    /// The Always rules of `project`, its own flow's added to the default flow's, for a session of `agent` starting
    /// there, from the engine's copy of the flows; `nil` without a copy, when no line runs there, and for an agent that
    /// runs no flows.
    func rules(ofProject project: URL, agent: AgentKind, on engine: isolated some FlowsEngine) async -> String? {
        guard let limit = engine.adapters[agent]?.agent.flowDialect?.rulesLimit, kept.copy != nil else { return nil }
        let assigned = await engine.preferences.entry(for: project).flow
        // Re-read after await: a copy sent meanwhile is the one the session starts with.
        guard let context = kept.copy?.rulesContext(assigned: assigned, limit: limit) else { return nil }
        if context.omitted > 0 {
            engine.log.info("Always rules cut to \(limit) characters, \(context.omitted) left out")
        }
        return context.text
    }

    /// The line `call` asks the check of and where it runs, as the engine has them now: the pane's workspace, what its
    /// project runs in the copy (``FlowsCopy/running(assigned:)``), the line only while it runs and reads as its hook
    /// was written.
    func checkTarget(ofAgent agentID: String?, _ call: FlowCheckCall, on engine: isolated some FlowsEngine) async
        -> FlowCheckTarget?
    {
        guard let agentID, let check = call.check, let place = engine.places.workspace(of: agentID),
            kept.copy != nil
        else { return nil }
        let project = URL(filePath: place.project, directoryHint: .isDirectory)
        let assigned = await engine.preferences.entry(for: project).flow
        // Re-read after await: the copy may have changed meanwhile.
        // Both flows of the project may have a check of one id: the fingerprint tells which the hook was written for.
        guard
            let line = kept.copy?.running(assigned: assigned)?.lines.first(where: {
                $0.id == call.line && $0.enabled && $0.checkFingerprint == check
            })
        else { return nil }
        let folder = URL(filePath: place.folder, directoryHint: .isDirectory)
        let added = (place.addedFolders ?? []).map { URL(filePath: $0, directoryHint: .isDirectory) }
        return FlowCheckTarget(line: line, folder: folder, folders: [folder] + added)
    }

    // MARK: - Plugins

    // The engine builds every flow of its copy into a plugin and points each project it knows at its flow: on each
    // copy a client sends (`flows.sync`), each change of a project's preferences, each new address of its hooks, each
    // project laid out and each `flows.plugins`. Its agents load the folder whatever the Mac does; an agent's start
    // takes it from `flows.plugins`.

    /// Gives the plugins' checks the URL the agents' hooks post to, and rebuilds them.
    ///
    /// Returns once rebuilt: an agent started after it gets the plugins of this address.
    func useHookURL(_ hookURL: String, on engine: isolated some FlowsEngine) async {
        guard let builder else { return }
        await builder.useHookURL(hookURL)
        // Re-read after await: a pass started meanwhile built with the URL before.
        _ = await linkPlugins(of: nil, on: engine).value
    }

    /// Links the plugin folders of the projects at `roots`, keeps them linked, and answers each one's folder.
    func pluginFolders(of roots: [String], on engine: isolated some FlowsEngine) async -> [FlowPluginFolder] {
        guard let builder else { return roots.map { FlowPluginFolder(root: $0, folder: nil) } }
        let urls = roots.map { URL(filePath: $0, directoryHint: .isDirectory) }
        let linked = await linkPlugins(of: urls, on: engine).value
        return roots.map { root in
            let key = Self.pluginKey(URL(filePath: root, directoryHint: .isDirectory))
            let folder = linked.contains(key) ? builder.projectFolder(forProject: Self.pluginRoot(key)) : nil
            return FlowPluginFolder(root: root, folder: folder?.path(percentEncoded: false))
        }
    }

    /// Links again the plugin folder of the project whose preferences changed, when the engine keeps it linked.
    func preferencesChanged(ofProject root: String, on engine: isolated some FlowsEngine) {
        let project = URL(filePath: root, directoryHint: .isDirectory)
        guard roots[Self.pluginKey(project)] != nil else { return }
        linkPlugins(of: [project], on: engine)
    }

    /// Builds the flows and links the projects at `roots`, every project it keeps linked for `nil`, after the pass
    /// before; the roots named are kept linked from then on.
    ///
    /// - Returns: The pass, which gives the normalized paths of the projects whose folder points at their flow.
    @discardableResult
    func linkPlugins(of roots: [URL]?, on engine: isolated some FlowsEngine) -> Task<Set<String>, Never> {
        let keys = roots.map { $0.map(Self.pluginKey) }
        for key in keys ?? [] where self.roots[key] == nil {
            self.roots[key] = Self.pluginRoot(key)
        }
        let previous = pass
        let pass = engine.background.run {
            _ = await previous?.value
            return await engine.isolated { await $0.flows.runPluginPass(keys, on: $0) }
        }
        self.pass = pass
        return pass
    }

    /// Builds the flows of the engine's copy and points the projects of `keys`, or all it keeps linked, at their flow.
    ///
    /// Without a copy it leaves the folders as they are: they were built from the last copy before the engine started.
    private func runPluginPass(_ keys: [String]?, on engine: isolated some FlowsEngine) async -> Set<String> {
        guard let builder, kept.copy != nil else { return [] }
        let roots = (keys ?? Array(self.roots.keys)).map { ($0, Self.pluginRoot($0)) }
        var assigned: [String: String] = [:]
        for (key, root) in roots {
            assigned[key] = await engine.preferences.entry(for: root).flow
        }
        // Re-read after await: the copy sent meanwhile is the one built.
        guard let copy = kept.copy else { return [] }
        let projects = roots.map { key, root in
            FlowPluginProject(
                root: root,
                flow: copy.running(assigned: assigned[key])?.slug,
                plugins: copy.runningPluginLinks(assigned: assigned[key])
            )
        }
        // One plugin a flow, as its projects run it: the default flow alone, every other added to it.
        let built = copy.flows.compactMap { copy.running(assigned: $0.slug) }
        let linked = await builder.sync(flows: built, projects: projects)
        return Set(linked.map(Self.pluginKey))
    }

    /// The normalized path of a project's root, links resolved: one project, one folder.
    private static func pluginKey(_ root: URL) -> String {
        PathKey.normalized(root)
    }

    private static func pluginRoot(_ key: String) -> URL {
        URL(filePath: key, directoryHint: .isDirectory)
    }
}
