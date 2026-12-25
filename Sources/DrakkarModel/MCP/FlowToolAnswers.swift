#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What the flow tools answer and check, the same on every machine: its engine checks over its copy of the Mac's flows,
/// and this Mac's window applies the change and answers with what it did; with no Mac the engine only proposes the
/// change for the Mac to take (``waitsForMac``).
///
/// The agent of Scratch reaches every flow. An agent of a project reaches only its project's own flow, which Drakkar
/// adds to the default flow: it never sees the default, another flow or another project, and changes its flow only
/// while no other project has it too.
package struct FlowToolAnswers: Sendable {
    /// The error of a flow tool while this Mac's window has not read the flows yet.
    package static let stillReading = "Drakkar is still reading the flows. Try again in a moment."

    /// Every flow.
    package var flows: [Flow]
    /// The flow every project runs.
    package var defaultFlow: Flow?
    /// The own flow of the caller's project, added to the default flow; `nil` in Scratch and for a project with none.
    package var projectFlow: Flow?
    /// True for the agent of Scratch.
    package var inScratch: Bool
    /// The lines that wait for the user's Allow.
    package var awaiting: Set<FlowLineRef>
    /// The words no name of a line or group may start with.
    package var reserved: [String]
    /// The agents a flow may have a folder for.
    package var agents: [AgentKind]
    /// What the agents run as they load a file.
    package var loading: any FlowLoadCommands
    /// The names of the projects that chose a flow, by its slug, which only the agent of Scratch is told; `nil` where
    /// they are unknown, which the answers leave out.
    package var chosenBy: [String: [String]]?
    /// The slugs of the flows more than one project has as its own: only the user changes those.
    package var shared: Set<String>
    /// The agents' changes of lines that work, waiting for the user's Allow, by the line.
    package var requests: [FlowLineRef: FlowRequest]
    /// A title lowercased and folded to Latin as far as the machine can, for the id of a new group
    /// (``FlowSlug/make(fromFolded:taken:fallback:reserved:)``).
    package var fold: @Sendable (String) -> String

    package init(
        flows: [Flow],
        defaultFlow: Flow?,
        projectFlow: Flow?,
        inScratch: Bool,
        awaiting: Set<FlowLineRef>,
        reserved: [String],
        agents: [AgentKind],
        loading: any FlowLoadCommands,
        chosenBy: [String: [String]]?,
        shared: Set<String> = [],
        requests: [FlowRequest] = [],
        fold: @escaping @Sendable (String) -> String
    ) {
        self.flows = flows
        self.defaultFlow = defaultFlow
        self.projectFlow = projectFlow
        self.inScratch = inScratch
        self.awaiting = awaiting
        self.reserved = reserved
        self.agents = agents
        self.loading = loading
        self.chosenBy = chosenBy
        self.shared = shared
        self.requests = AgentRequests(requests).bySubject
        self.fold = fold
    }

    // MARK: - Texts

    /// Where the agent of Scratch learns that only the user picks flows for projects.
    package static let choiceNote =
        "Which flow a project uses, and the default flow, only the user changes, in Settings › Flows; "
        + "ask the user to do it there."

    /// Where an agent of a project learns what its project's flow is to it.
    package static let ownFlowNote =
        "Drakkar adds this project's own flow to the default flow every project runs. The default flow, and which "
        + "flow a project has, only the user changes, in Settings › Flows."

    /// The answer about the flow of a project that has none of its own.
    package static let noOwnFlow = "This project has no flow of its own yet; create one with flow_save if needed."

    /// The refusal of a second flow of a project's own.
    package static func hasOwnFlow(_ name: String) -> String {
        "This project already has its flow \(name); change it with flow_file_save and flow_group_save."
    }

    /// The refusal of a change of a flow another project has too.
    package static func sharedFlow(_ name: String) -> String {
        "\(name) is shared with other projects: only the user changes it, in Settings › Flows."
    }

    package static let groupSwitch =
        "Only the user turns a group on or off, in Settings › Flows: ask the user to do it there."

    /// The answer about a flow the caller does not reach, naming nothing else.
    package static func noFlow(_ reference: String) -> String {
        "Drakkar has no flow \(reference)."
    }

    package static let noFlows = "Drakkar has no flows to change."

    /// The answer of a flow tool on a machine the Mac has not sent its flows to yet.
    package static let noCopyYet =
        "Drakkar's flows have not reached this server yet: the user's Mac sends them once it connects. Try again then."

    /// The answer of a change a machine with no Mac keeps for the Mac: nothing changed yet.
    package static let waitsForMac =
        "Not changed yet: you run on a server, and Drakkar changes flows only on the user's Mac. The change waits "
        + "there for the user, who sees it as yours once the Mac connects; flow_get shows the flow as it is until then."

    /// What `flow_save` tells of a duplicate an agent of a project made: no project has it.
    package static let duplicateNote =
        "The copy is no project's flow, and you, the agent, don't see it: only the user gives it to a project, in "
        + "Settings › Flows."

    // MARK: - Reading

    /// The flows the caller reaches: every flow in Scratch, else its project's own flow alone.
    private var reachable: [Flow] {
        inScratch ? flows : projectFlow.map { [$0] } ?? []
    }

    /// `flows_list`: in Scratch every flow, the default marked; for an agent of a project only its own flow, or none;
    /// `project` names that project.
    package func list(project: String?) -> JSONValue {
        let items: [JSONValue] = reachable.map { flow in
            withScope(
                [
                    "flow": .string(flow.slug),
                    "name": .string(flow.name),
                    "this_project": .bool(flow.slug == projectFlow?.slug),
                    "lines": .number(Double(flow.lines.count)),
                    "groups": .array(
                        flow.groups.map {
                            ["group": .string($0.id), "name": .string($0.name), "enabled": .bool($0.enabled)]
                        }
                    ),
                ],
                of: flow
            )
        }
        let note = inScratch ? Self.choiceNote : projectFlow == nil ? Self.noOwnFlow : Self.ownFlowNote
        var list: [String: JSONValue] = ["flows": .array(items), "note": .string(note)]
        if let project { list["project"] = .string(project) }
        return .object(list)
    }

    /// `flow_get`: the flow, its groups and its lines with their files, which wait for Allow and which work now.
    package func get(_ flow: Flow) -> JSONValue {
        let runnable = FlowsCopy.runnable(flow, awaiting: awaiting)
        let lines: [JSONValue] = flow.lines.map { line in
            let ref = FlowLineRef(flow: flow.slug, line: line.id)
            var object = Self.fields(of: line)
            if let request = requests[ref] {
                object["change_waiting_for_allow"] =
                    request.change.proposed(over: line).map { .object(Self.fields(of: $0)) } ?? "deletion"
            }
            if awaiting.contains(ref) { object["waiting_for_allow"] = true }
            if let lost = line.lost { object["off_because"] = .string(Self.reason(for: lost)) }
            object["active"] = .bool(runnable.line(line.id)?.enabled == true)
            return .object(object)
        }
        let groups: [JSONValue] = flow.groups.map { group in
            [
                "group": .string(group.id), "name": .string(group.name), "about": .string(group.about),
                "enabled": .bool(group.enabled),
            ]
        }
        let answer: JSONValue = [
            "flow": .string(flow.slug),
            "name": .string(flow.name),
            "this_project": .bool(flow.slug == projectFlow?.slug),
            "groups": .array(groups),
            "lines": .array(lines),
        ]
        return withScope(answer, of: flow)
    }

    /// Why a line came over off from the format before, and what to do.
    static func reason(for lost: FlowLoss) -> String {
        switch lost {
        case .filesChanged:
            "It ran only when files changed, which hooks can't tell. Have the script itself exit 0 when nothing changed."
        case .handTo:
            "It handed the reply to a subagent by itself, which hooks can't. Now it reminds the agent to do it."
        case .blockOnce:
            "It stopped you once for each objection; hooks stop you each time a check fails. Have the script itself "
                + "remember what it said."
        case .plugin: "It loaded an imported plugin; the agent installs plugins itself."
        case .unanswered: "An agent added it and the user had not answered."
        case .unreadable: "Its file did not read; the text is kept as it was."
        }
    }

    private static func fields(of line: FlowLine) -> [String: JSONValue] {
        var object: [String: JSONValue] = [
            "path": .string(line.id), "name": .string(line.title), "enabled": .bool(line.enabled),
        ]
        if !line.about.isEmpty { object["about"] = .string(line.about) }
        if let group = line.group { object["group"] = .string(group) }
        let others: [JSONValue] = line.files.map { file in
            let path: JSONValue = .string("\(line.id)/\(file.path)")
            guard let text = String(data: file.data, encoding: .utf8), !file.data.contains(0) else {
                return ["path": path, "bytes": .number(Double(file.data.count))]
            }
            return ["path": path, "text": .string(text)]
        }
        object["files"] = .array([["path": .string(line.place.mainPath), "text": .string(line.text)]] + others)
        return object
    }

    /// `object` with what the caller may know of `flow` beside it: in Scratch whether it is the default and, where
    /// known, the projects that chose it (`chosen_by`); for an agent of a project whether another project has it too.
    private func withScope(_ object: JSONValue, of flow: Flow) -> JSONValue {
        guard var fields = object.objectValue else { return object }
        guard inScratch else {
            fields["shared"] = .bool(shared.contains(flow.slug))
            return .object(fields)
        }
        fields["default"] = .bool(flow.slug == defaultFlow?.slug)
        if let chosenBy { fields["chosen_by"] = .array((chosenBy[flow.slug] ?? []).map(JSONValue.string)) }
        return .object(fields)
    }

    // MARK: - Checks

    /// The flow named by `reference` (slug, then name in any case), or the caller's project flow for `nil`; an agent of
    /// a project finds only its project's own flow.
    package func resolve(_ reference: String?) throws(FlowToolArgumentError) -> Flow {
        guard !flows.isEmpty else { throw FlowToolArgumentError(Self.noFlows) }
        guard inScratch else {
            guard let own = projectFlow else {
                throw FlowToolArgumentError(reference.map(Self.noFlow) ?? Self.noOwnFlow)
            }
            guard let reference else { return own }
            guard own.slug == reference || own.name.equalsIgnoringCase(reference) else {
                throw FlowToolArgumentError(Self.noFlow(reference))
            }
            return own
        }
        guard let reference else {
            throw FlowToolArgumentError("You, the agent, are in Scratch, with no flow of your own: name the flow.")
        }
        if let flow = flows.first(where: { $0.slug == reference }) { return flow }
        if let flow = flows.first(where: { $0.name.equalsIgnoringCase(reference) }) {
            return flow
        }
        let names = flows.map { "\($0.slug) (\($0.name))" }.joined(separator: ", ")
        throw FlowToolArgumentError("Drakkar has no flow \(reference). Flows: \(names).")
    }

    /// The flow named by `reference` that the caller may change (``resolve(_:)``): for an agent of a project only its
    /// project's own flow, and only while no other project has it.
    package func changeable(_ reference: String?) throws(FlowToolArgumentError) -> Flow {
        let flow = try resolve(reference)
        if !inScratch, shared.contains(flow.slug) { throw FlowToolArgumentError(Self.sharedFlow(flow.name)) }
        return flow
    }

    /// Refuses a new flow of an agent of a project that has its own: a project has one, and a new flow becomes it.
    package func checkCreate() throws(FlowToolArgumentError) {
        if !inScratch, let own = projectFlow { throw FlowToolArgumentError(Self.hasOwnFlow(own.name)) }
    }

    /// Where `path` leads in a flow.
    package func place(_ path: String) throws(FlowToolArgumentError) -> (place: FlowPlace, file: String?) {
        guard let found = FlowPlace.parse(path, agents: agents) else {
            let own = agents.map { "\($0.rawValue)/rules, skills, agents, hooks" }.joined(separator: "; ")
            throw FlowToolArgumentError(
                "\(path) is not a place in a flow: use rules/<name>.md, skills/<name>/…, or a folder of one agent (\(own))."
            )
        }
        guard FlowSlug.isValid(found.place.name, reserved: reserved) else {
            throw FlowToolArgumentError(
                "\(found.place.name) is not a name in a flow: use kebab-case, such as run-tests."
            )
        }
        return found
    }

    /// What `flow_file_save` asks to write: the line and the one it replaces, as a change waiting for Allow leaves it;
    /// `nil` for a new line.
    package func line(_ parsed: FlowFileArguments, in flow: Flow) throws(FlowToolArgumentError)
        -> (line: FlowLine, existing: FlowLine?)
    {
        let (place, file) = try place(parsed.path)
        let existing = asked(place.path, in: flow)
        let line = try parsed.line(at: place, file: file, replacing: existing, groups: flow.groups, loading: loading)
        return (line, existing)
    }

    /// What `flow_file_delete` asks: the line at `path`, and what is left of it without the file named; `nil` when the
    /// whole line goes.
    package func deletion(of path: String, in flow: Flow) throws(FlowToolArgumentError)
        -> (line: FlowLine, left: FlowLine?)
    {
        let (place, file) = try place(path)
        guard let line = asked(place.path, in: flow) else {
            throw FlowToolArgumentError("Flow \(flow.slug) has no \(path); flow_get lists its files.")
        }
        guard let file else { return (line, nil) }
        guard line.file(file) != nil else {
            throw FlowToolArgumentError("Flow \(flow.slug) has no \(path); flow_get lists its files.")
        }
        var left = line
        left.files.removeAll { $0.path == file }
        return (line, left)
    }

    /// Line `id` of `flow` as a change waiting for Allow leaves it.
    private func asked(_ id: String, in flow: Flow) -> FlowLine? {
        flow.line(id).map { line in
            requests[FlowLineRef(flow: flow.slug, line: id)]?.change.proposed(over: line) ?? line
        }
    }

    /// The group `parsed` asks for: `existing` changed, or a new group, on unless it says otherwise.
    package func group(_ parsed: FlowGroupArguments, existing: FlowGroup?, in flow: Flow) throws(FlowToolArgumentError)
        -> FlowGroup
    {
        if let id = parsed.group, !FlowSlug.isValid(id, reserved: reserved) {
            throw FlowToolArgumentError("`group` must be kebab-case, such as planning.")
        }
        guard var group = existing else {
            guard let name = parsed.name else {
                throw FlowToolArgumentError(
                    "`name` is required for a new group: flow \(flow.slug) has no group \(parsed.group ?? "")."
                )
            }
            // Ids lines already name count as taken, so a made-up id does not wake lines up.
            let taken = Set(flow.groups.map(\.id) + flow.lines.compactMap(\.group))
            let id =
                parsed.group
                ?? FlowSlug.make(fromFolded: fold(name), taken: taken, fallback: "group", reserved: reserved)
            return FlowGroup(id: id, name: name, about: parsed.about ?? "", enabled: parsed.enabled ?? true)
        }
        // It starts or stops all the group's lines at once; the user does that, seeing them.
        if let enabled = parsed.enabled, enabled != group.enabled { throw FlowToolArgumentError(Self.groupSwitch) }
        group.name = parsed.name ?? group.name
        group.about = parsed.about ?? group.about
        return group
    }

    /// The answer of a save that changes nothing.
    package static func unchanged(flow: String, _ key: String, _ id: String) -> JSONValue {
        .object(["flow": .string(flow), key: .string(id), "note": "Nothing changed."])
    }
}
