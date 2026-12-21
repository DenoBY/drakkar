import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

// The changes of the flows the agents make with the flow tools: this Mac's window applies those its host checked for
// its agents (``FlowsStore/applyAgentChange(_:by:scope:)``), and those the agents of a host asked for with no Mac
// (`flows.proposals`), which the host keeps until the Mac takes them, the same way: with the same refusals, the same
// wait for the user's Allow on a line that runs something, and the same notice with Allow and Undo.
extension FlowsStore {
    /// Applies the proposals of `host` that the store has not taken yet, then tells the host they are taken; one taken
    /// before that the host tells again is told taken again.
    func take(_ proposals: [FlowProposal], from host: FlowsHost) async {
        for proposal in proposals {
            if takenProposals.insert(proposal.id).inserted { await apply(proposal, from: host) }
            hosts[host]?.untold.insert(proposal.id)
        }
        await tellTaken(to: host)
    }

    /// Tells `host` of the proposals the store took that it was not told of; those it does not take are told again
    /// when it connects again: a later run of the app would apply them twice, such as a flow it creates.
    func tellTaken(to host: FlowsHost) async {
        guard let followed = hosts[host], !followed.untold.isEmpty else { return }
        let ids = followed.untold
        do {
            try await HostFlows(client: followed.client).take(ids.sorted { $0.uuidString < $1.uuidString })
            // Re-check after await: the host may have been replaced meanwhile.
            if hosts[host]?.client === followed.client { hosts[host]?.untold.subtract(ids) }
        } catch {
            Self.proposalLog.error("Proposals not taken on their host", error: error)
        }
    }

    /// Applies `proposal` as a change of its agent, and shows it.
    private func apply(_ proposal: FlowProposal, from host: FlowsHost) async {
        do throws(FlowProposalRefusal) {
            let scope = try await scope(of: proposal, from: host)
            let author = FlowChangeAuthor(agent: proposal.agent, agentID: proposal.agentID, host: host)
            try await applyAgentChange(proposal.change, by: author, scope: scope)
        } catch {
            if let failure = error.failure {
                Self.proposalLog.error("A proposal of a flow change was refused", error: failure, context: error.reason)
            } else {
                Self.proposalLog.error("A proposal of a flow change was refused", detail: error.reason)
            }
        }
    }

    /// Applies `change` as one `author` made with the flow tools, as far as `scope` lets it: with the flow tools'
    /// refusals, a line that runs something waiting for the user's Allow, remembered for Undo and shown as a notice.
    ///
    /// - Returns: What it did, which the agent's answer tells.
    /// - Throws: `FlowProposalRefusal` when the flow tools or the flows refuse it now.
    @discardableResult
    func applyAgentChange(_ change: FlowProposalChange, by author: FlowChangeAuthor, scope: ProposalScope)
        async throws(FlowProposalRefusal) -> AppliedFlowChange
    {
        switch change {
        case .saveLine(let slug, let line):
            try check(slug, in: scope)
            return try await saveLine(line, in: slug, by: author)
        case .deleteLine(let slug, let id):
            try check(slug, in: scope)
            return try await deleteLine(id, in: slug, by: author)
        case .saveSet(let slug, let set):
            try check(slug, in: scope)
            return try await saveSet(set, in: slug, by: author)
        case .createFlow(let name):
            if case .project(_, let own?) = scope {
                let answer = FlowToolAnswers.hasOwnFlow(flow(own)?.name ?? own)
                throw FlowProposalRefusal("a second flow of \(own)", answer: answer)
            }
            return try await makeFlow(named: name, from: nil, by: author, scope: scope)
        case .duplicateFlow(let slug, let name):
            try check(slug, in: scope)
            return try await makeFlow(named: name, from: slug, by: author, scope: .everything)
        case .renameFlow(let slug, let name):
            try check(slug, in: scope)
            return try await renameFlow(slug, to: name, by: author)
        }
    }

    /// Refuses a change of the flow `slug` that `scope` does not let the agent make.
    private func check(_ slug: String, in scope: ProposalScope) throws(FlowProposalRefusal) {
        try scope.check(slug, named: flow(slug)?.name ?? slug, shared: sharedFlows)
    }

    private func saveLine(_ proposed: FlowLine, in slug: String, by author: FlowChangeAuthor)
        async throws(FlowProposalRefusal) -> AppliedFlowChange
    {
        let agent = author.agent
        let line = try Self.read(proposed, reserved: reservedNames)
        let existing = try flow(named: slug).line(line.id)
        try Self.check(line, replacing: existing)
        guard line != existing else { return .answered(FlowToolAnswers.unchanged(flow: slug, "line", line.id)) }
        try await perform { () throws(FlowStoreError) in
            try await saveLine(line, in: slug, approvedByUser: false, changedBy: .agent(agent))
        }
        let undo = remember(.line(flow: slug, id: line.id, previous: existing, written: line), by: agent)
        let title = FlowChangeText.lineTitle(line, previous: existing, agent: agent, loading: loading)
        let waiting = isAwaitingApproval(line.id, in: slug)
        let allowing = waiting && FlowChangeText.showsAllItRuns(line, title: title) ? line : nil
        notify(title, by: author, flow: slug, line: line.id, allowing: allowing, undo: undo)
        return .answered(
            FlowToolAnswers.lineSaved(
                flow: slug,
                line: line.id,
                created: existing == nil,
                waiting: waiting,
                allowOnNotice: allowing != nil
            )
        )
    }

    private func deleteLine(_ id: String, in slug: String, by author: FlowChangeAuthor)
        async throws(FlowProposalRefusal) -> AppliedFlowChange
    {
        guard let line = try flow(named: slug).line(id) else {
            throw FlowProposalRefusal("no line \(id)", failure: .noSuchLine(flow: slug, line: id))
        }
        try await perform { () throws(FlowStoreError) in try await deleteLine(id, in: slug) }
        let undo = remember(.line(flow: slug, id: id, previous: line, written: nil), by: author.agent)
        let title = FlowChangeText.title(author.agent, "removed", line: line, loading: loading)
        notify(title, by: author, flow: slug, line: id, undo: undo)
        return .answered(FlowToolAnswers.lineDeleted(flow: slug, line: id))
    }

    private func saveSet(_ set: FlowSet, in slug: String, by author: FlowChangeAuthor)
        async throws(FlowProposalRefusal) -> AppliedFlowChange
    {
        let flow = try flow(named: slug)
        let existing = flow.set(set.id)
        try Self.check(set, replacing: existing, in: flow)
        guard set != existing else { return .answered(FlowToolAnswers.unchanged(flow: slug, "set", set.id)) }
        try await perform { () throws(FlowStoreError) in
            try await saveSet(set, in: slug, changedBy: .agent(author.agent))
        }
        let undo = remember(.set(flow: slug, id: set.id, previous: existing, written: set), by: author.agent)
        let title = FlowChangeText.setTitle(set, previous: existing, agent: author.agent)
        notify(title, by: author, flow: slug, undo: undo)
        return .answered(FlowToolAnswers.setSaved(flow: slug, set: set, created: existing == nil))
    }

    /// Creates the flow `name`, a copy of the flow `source` when there is one; a new flow of an agent of a project
    /// becomes that project's own.
    private func makeFlow(
        named name: String,
        from source: String?,
        by author: FlowChangeAuthor,
        scope: ProposalScope
    ) async throws(FlowProposalRefusal) -> AppliedFlowChange {
        let copied = try source.map { (slug) throws(FlowProposalRefusal) in try flow(named: slug).slug }
        let slug = try await perform { () throws(FlowStoreError) -> String in
            if let copied {
                try await duplicateFlow(copied, named: name)
            } else {
                try await createFlow(named: name)
            }
        }
        let made = try flow(named: slug)
        if case .project(let root, _) = scope { await choose(slug, forProject: root, on: author.host) }
        let undo = remember(.createdFlow(slug, lines: made.lines), by: author.agent)
        let title = "\(author.agent.name) \(copied == nil ? "created" : "duplicated") a flow · \(made.name)"
        notify(title, by: author, flow: slug, undo: undo)
        return .flow(copied == nil ? .create : .duplicate, slug: slug, name: made.name)
    }

    private func renameFlow(_ slug: String, to name: String, by author: FlowChangeAuthor)
        async throws(FlowProposalRefusal) -> AppliedFlowChange
    {
        let previous = try flow(named: slug).name
        try await perform { () throws(FlowStoreError) in try await renameFlow(slug, to: name) }
        let renamed = flow(slug)?.name ?? name
        let undo = remember(.renamedFlow(slug, previous: previous, written: renamed), by: author.agent)
        notify("\(author.agent.name) renamed a flow · \(renamed)", by: author, flow: slug, undo: undo)
        return .flow(.rename, slug: slug, name: renamed)
    }

    // MARK: - Scope

    /// What the agent of `proposal` may change: every flow for one outside a project, else its project's own flow, as
    /// the project's checkout on `host` names it.
    private func scope(of proposal: FlowProposal, from host: FlowsHost) async throws(FlowProposalRefusal)
        -> ProposalScope
    {
        guard let workspace = proposal.workspace else { return .everything }
        let root = URL(filePath: workspace.project, directoryHint: .isDirectory)
        guard let assigned = await assignedFlow(of: root, on: host) else {
            throw FlowProposalRefusal("the flow of its project is not known here")
        }
        let own = assigned.flatMap(flow(_:)).flatMap { $0.slug == defaultFlow?.slug ? nil : $0.slug }
        return .project(root: root, own: own)
    }

    /// The flow the checkout at `root` on `host` names, `.some(nil)` for none; `nil` when its server's preferences
    /// can't be read.
    private func assignedFlow(of root: URL, on host: FlowsHost) async -> String?? {
        guard case .server = host, app?.serverPlace(at: PathKey.normalized(root)) == nil else {
            return .some(assignedFlow(forProject: root))
        }
        guard let client = hosts[host]?.client,
            let entries = await HostProjectPreferences(client: client).load()
        else { return nil }
        let key = PathKey.normalized(root)
        return .some(entries.first { PathKey.normalized($0.root) == key }?.flow)
    }

    /// Makes `slug` the own flow of the checkout at `root` on `host`: through the window's store of its place when it
    /// shows one, else on its server directly.
    private func choose(_ slug: String, forProject root: URL, on host: FlowsHost) async {
        guard case .server = host, app?.serverPlace(at: PathKey.normalized(root)) == nil else {
            setFlow(slug, forProject: root)
            return
        }
        guard let client = hosts[host]?.client else { return }
        let storage = HostProjectPreferences(client: client)
        let key = PathKey.normalized(root)
        let kept = await storage.load()?.first { PathKey.normalized($0.root) == key }
        let previous = kept ?? ProjectPreferences(root: root)
        var chosen = previous
        chosen.flow = slug
        storage.keep(chosen, previous: previous)
        await storage.flush()
        scheduleSync()
    }

    /// The flow `slug`, or a refusal.
    private func flow(named slug: String) throws(FlowProposalRefusal) -> Flow {
        guard let flow = flow(slug) else { throw FlowProposalRefusal("no flow \(slug)", failure: .noSuchFlow(slug)) }
        return flow
    }

    /// Runs a change of the store, its failure a refusal.
    @discardableResult
    private func perform<Result>(_ change: () async throws(FlowStoreError) -> Result) async throws(FlowProposalRefusal)
        -> Result
    {
        do {
            return try await change()
        } catch {
            throw FlowProposalRefusal("the flows refused the change", failure: error)
        }
    }

    /// Refuses a line the flow tools would not write: a plugin line, which only the user imports.
    private static func check(_ line: FlowLine, replacing existing: FlowLine?) throws(FlowProposalRefusal) {
        if case .plugin = line.kind { throw FlowProposalRefusal("a plugin line") }
        if case .plugin = existing?.kind { throw FlowProposalRefusal("a plugin line") }
    }

    /// The line as its own file reads back, the checks of a line written by hand passed, as the flow tools write it.
    private static func read(_ line: FlowLine, reserved: [String]) throws(FlowProposalRefusal) -> FlowLine {
        do {
            return try FlowFile.parseLine(FlowFile.serialize(line), id: line.id, reserved: reserved)
        } catch {
            throw FlowProposalRefusal("a line that is not one of a flow's files: \(ErrorText.of(error))")
        }
    }

    /// Refuses a set the flow tools would not write: one turned on, which only the user does, and a new set with an
    /// id lines already name, which would wake them.
    private static func check(_ set: FlowSet, replacing existing: FlowSet?, in flow: Flow) throws(FlowProposalRefusal) {
        if let existing {
            if set.enabled, !existing.enabled { throw FlowProposalRefusal("a set turned on") }
        } else if flow.lines.contains(where: { $0.set == set.id }) {
            throw FlowProposalRefusal("a new set lines already name")
        }
    }

    /// Shows the change of `author` as the notice of an agent's change: in the window of its tab for an agent of a
    /// project of this Mac, in the front window for the agent of Scratch and for one of a server, named by its machine.
    private func notify(
        _ title: String,
        by author: FlowChangeAuthor,
        flow: String,
        line: String? = nil,
        allowing: FlowLine? = nil,
        undo: UUID
    ) {
        guard let app else { return }
        let agent = author.agent
        var window = app.appNoticeWindow
        var detail = agent.name
        var source = NoticeSource.app
        var server: String?
        switch (author.host, author.agentID.flatMap(app.toolCaller(ofAgent:))) {
        case (.server(let machine), _):
            detail = "\(agent.name) on \(machine)"
            server = machine
        case (.thisMac, .project(let place)?):
            // The place names the workspace (its branch's name), not the tab: a tab may be titled "flow: Mine".
            let workspace = place.project.workspace(of: place.tab)
            let name = workspace.isMain ? place.project.mainName : workspace.name
            window = app.noticeWindow(for: place.project)
            detail = "\(agent.name) in \(place.project.project.name) · \(name)"
            source = place.project.noticeSource(of: place.tab, agent: agent)
        case (.thisMac, .scratch?):
            detail = "\(agent.name) in \(ScratchStore.name)"
            source = .scratch(agent: agent)
        case (.thisMac, nil):
            break
        }
        guard case .project(let windowID)? = window else { return }
        var notice = FlowNotice(
            windowID: windowID,
            agent: agent,
            title: title,
            detail: detail,
            flow: flow,
            line: line,
            allowing: allowing,
            change: undo
        )
        notice.machine = server
        show(notice, from: source)
    }

    private static let proposalLog = DrakkarLog(.flows)
}

/// What the agent of a proposal may change, as the flow tools let it.
enum ProposalScope {
    /// Every flow: an agent outside a project.
    case everything
    /// The own flow of the project at `root`, by its slug; `nil` while it has none.
    case project(root: URL, own: String?)

    /// Refuses a change of the flow `slug`, named `name`, the agent may not make: another flow than its project's
    /// own, which its agent does not see, or one in `shared`, which other projects have too.
    func check(_ slug: String, named name: String, shared: Set<String>) throws(FlowProposalRefusal) {
        guard case .project(_, let own) = self else { return }
        guard own == slug else {
            throw FlowProposalRefusal("a flow that is not its project's own", answer: FlowToolAnswers.noFlow(slug))
        }
        if shared.contains(slug) {
            throw FlowProposalRefusal("a flow other projects have too", answer: FlowToolAnswers.sharedFlow(name))
        }
    }
}

/// Why the Mac did not apply a proposal: what it would change is gone, or the flow tools refuse it.
struct FlowProposalRefusal: Error {
    let reason: String
    /// The flows' refusal, `nil` for one of the flow tools.
    let failure: FlowStoreError?
    /// The flow tools' own refusal as the agent reads it, `nil` for one the tools leave to ``reason``.
    let answer: String?

    init(_ reason: String, failure: FlowStoreError? = nil, answer: String? = nil) {
        self.reason = reason
        self.failure = failure
        self.answer = answer
    }
}

/// Who made a change of the flows with the flow tools.
struct FlowChangeAuthor {
    let agent: AgentKind
    /// The agent's pane, `nil` for an agent outside one.
    let agentID: String?
    /// The host whose agent it is.
    let host: FlowsHost
}

/// What an agent's change of the flows did, which its answer tells.
enum AppliedFlowChange {
    /// A line or set saved, a line removed, or nothing changed as the flow is that way already: the answer.
    case answered(JSONValue)
    /// The flow `slug` made or renamed by `action`, named `name` as the flows keep it.
    case flow(FlowSaveArguments.Action, slug: String, name: String)

    /// What the agent's tool answers, an agent of a project, `inProject`, hearing what a flow it made is to it.
    func answer(inProject: Bool) -> JSONValue {
        switch self {
        case .answered(let answer): answer
        case .flow(let action, let slug, let name):
            FlowToolAnswers.flowSaved(action, flow: slug, name: name, inProject: inProject)
        }
    }
}
