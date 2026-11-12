import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation
import os

// The changes of the flows the agents of a host asked for (`flows.proposals`): the host keeps them until the Mac takes
// them, and the Mac applies each as a change its own agent made through the flow tools: nothing that runs is allowed
// by it, a line that runs something waits for the user's Allow, and the notice offers Allow and Undo as for an agent
// of this Mac. What the flow tools refuse an agent, the Mac refuses a proposal too.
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
            Self.proposalLog.error("Proposals not taken on their host: \(String(describing: error), privacy: .public)")
        }
    }

    /// Applies `proposal` as a change of its agent, and shows it.
    private func apply(_ proposal: FlowProposal, from host: FlowsHost) async {
        do throws(FlowProposalRefusal) {
            switch proposal.change {
            case .saveLine(let slug, let line): try await saveLine(line, in: slug, proposal, from: host)
            case .deleteLine(let slug, let id): try await deleteLine(id, in: slug, proposal, from: host)
            case .saveSet(let slug, let set): try await saveSet(set, in: slug, proposal, from: host)
            case .createFlow(let name): try await makeFlow(named: name, from: nil, proposal, host: host)
            case .duplicateFlow(let slug, let name): try await makeFlow(named: name, from: slug, proposal, host: host)
            case .renameFlow(let slug, let name): try await renameFlow(slug, to: name, proposal, from: host)
            }
        } catch {
            Self.proposalLog.error("A proposal of a flow change was refused: \(error.reason, privacy: .private)")
        }
    }

    private func saveLine(_ proposed: FlowLine, in slug: String, _ proposal: FlowProposal, from host: FlowsHost)
        async throws(FlowProposalRefusal)
    {
        let agent = proposal.agent
        let line = try Self.read(proposed, reserved: reservedNames)
        let existing = try flow(named: slug).line(line.id)
        try Self.check(line, replacing: existing)
        guard line != existing else { return }
        try await perform { () throws(FlowStoreError) in
            try await saveLine(line, in: slug, approvedByUser: false, changedBy: .agent(agent))
        }
        let undo = remember(.line(flow: slug, id: line.id, previous: existing, written: line), by: agent)
        let title = FlowChangeText.lineTitle(line, previous: existing, agent: agent, loading: loading)
        let waiting = isAwaitingApproval(line.id, in: slug)
        let allowing = waiting && FlowChangeText.showsAllItRuns(line, title: title) ? line : nil
        notify(title, about: proposal, from: host, flow: slug, line: line.id, allowing: allowing, undo: undo)
    }

    private func deleteLine(_ id: String, in slug: String, _ proposal: FlowProposal, from host: FlowsHost)
        async throws(FlowProposalRefusal)
    {
        guard let line = try flow(named: slug).line(id) else { throw FlowProposalRefusal("no line \(id)") }
        try await perform { () throws(FlowStoreError) in try await deleteLine(id, in: slug) }
        let undo = remember(.line(flow: slug, id: id, previous: line, written: nil), by: proposal.agent)
        let title = FlowChangeText.title(proposal.agent, "removed", line: line, loading: loading)
        notify(title, about: proposal, from: host, flow: slug, line: id, undo: undo)
    }

    private func saveSet(_ set: FlowSet, in slug: String, _ proposal: FlowProposal, from host: FlowsHost)
        async throws(FlowProposalRefusal)
    {
        let flow = try flow(named: slug)
        let existing = flow.set(set.id)
        try Self.check(set, replacing: existing, in: flow)
        guard set != existing else { return }
        try await perform { () throws(FlowStoreError) in
            try await saveSet(set, in: slug, changedBy: .agent(proposal.agent))
        }
        let undo = remember(.set(flow: slug, id: set.id, previous: existing, written: set), by: proposal.agent)
        let title = FlowChangeText.setTitle(set, previous: existing, agent: proposal.agent)
        notify(title, about: proposal, from: host, flow: slug, undo: undo)
    }

    /// Creates the flow `name`, a copy of the flow `source` when there is one.
    private func makeFlow(named name: String, from source: String?, _ proposal: FlowProposal, host: FlowsHost)
        async throws(FlowProposalRefusal)
    {
        let copied = try source.map { (slug) throws(FlowProposalRefusal) in try flow(named: slug).slug }
        let slug = try await perform { () throws(FlowStoreError) -> String in
            if let copied {
                try await duplicateFlow(copied, named: name)
            } else {
                try await createFlow(named: name)
            }
        }
        guard let made = flow(slug) else { return }
        let undo = remember(.createdFlow(slug, lines: made.lines), by: proposal.agent)
        let title = "\(proposal.agent.name) \(copied == nil ? "created" : "duplicated") a flow · \(made.name)"
        notify(title, about: proposal, from: host, flow: slug, undo: undo)
    }

    private func renameFlow(_ slug: String, to name: String, _ proposal: FlowProposal, from host: FlowsHost)
        async throws(FlowProposalRefusal)
    {
        let previous = try flow(named: slug).name
        try await perform { () throws(FlowStoreError) in try await renameFlow(slug, to: name) }
        let renamed = flow(slug)?.name ?? name
        let undo = remember(.renamedFlow(slug, previous: previous, written: renamed), by: proposal.agent)
        notify(
            "\(proposal.agent.name) renamed a flow · \(renamed)",
            about: proposal,
            from: host,
            flow: slug,
            undo: undo
        )
    }

    /// The flow `slug`, or a refusal.
    private func flow(named slug: String) throws(FlowProposalRefusal) -> Flow {
        guard let flow = flow(slug) else { throw FlowProposalRefusal("no flow \(slug)") }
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
            throw FlowProposalRefusal(String(describing: error))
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
            throw FlowProposalRefusal("a line that is not one of a flow's files: \(error)")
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

    /// Shows the change of `proposal` as the notice of an agent's change: in the window of its tab for an agent of
    /// this Mac, in the front window for one of a server, named by its machine.
    private func notify(
        _ title: String,
        about proposal: FlowProposal,
        from host: FlowsHost,
        flow: String,
        line: String? = nil,
        allowing: FlowLine? = nil,
        undo: UUID
    ) {
        guard let app else { return }
        var window = app.appNoticeWindow
        var detail = proposal.agent.name
        var source = NoticeSource.app
        var server: String?
        switch host {
        case .server(let machine):
            detail = "\(proposal.agent.name) on \(machine)"
            server = machine
        case .thisMac:
            if let agentID = proposal.agentID, case .project(let place)? = app.toolCaller(ofAgent: agentID) {
                let workspace = place.project.workspace(of: place.tab)
                let name = workspace.isMain ? place.project.mainName : workspace.name
                window = app.noticeWindow(for: place.project)
                detail = "\(proposal.agent.name) in \(place.project.project.name) · \(name)"
                source = place.project.noticeSource(of: place.tab, agent: proposal.agent)
            }
        }
        guard case .project(let windowID)? = window else { return }
        var notice = FlowNotice(
            windowID: windowID,
            agent: proposal.agent,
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

    private static let proposalLog = Logger(subsystem: "dev.drakkar", category: "flows")
}

/// Why the Mac did not apply a proposal: what it would change is gone, or the flow tools refuse it.
struct FlowProposalRefusal: Error {
    let reason: String

    init(_ reason: String) {
        self.reason = reason
    }
}
