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
    /// The words no line id or set id may start with.
    package var reserved: [String]
    /// The names of the projects that chose a flow, by its slug, which only the agent of Scratch is told; `nil` where
    /// they are unknown, which the answers leave out.
    package var chosenBy: [String: [String]]?
    /// The slugs of the flows more than one project has as its own: only the user changes those.
    package var shared: Set<String>
    /// The agents' changes of lines that work, waiting for the user's Allow, by the line.
    package var requests: [FlowLineRef: FlowRequest]
    /// A title lowercased and folded to Latin as far as the machine can, for the id of a new line or set
    /// (``FlowSlug/make(fromFolded:taken:fallback:reserved:)``).
    package var fold: @Sendable (String) -> String

    package init(
        flows: [Flow],
        defaultFlow: Flow?,
        projectFlow: Flow?,
        inScratch: Bool,
        awaiting: Set<FlowLineRef>,
        reserved: [String],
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
        "This project already has its flow \(name); change it with flow_line_save and flow_set_save."
    }

    /// The refusal of a change of a flow another project has too.
    package static func sharedFlow(_ name: String) -> String {
        "\(name) is shared with other projects: only the user changes it, in Settings › Flows."
    }

    package static let setSwitch =
        "Only the user turns a set on or off, in Settings › Flows: ask the user to do it there."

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
                    "sets": .array(
                        flow.sets.map {
                            ["set": .string($0.id), "name": .string($0.name), "enabled": .bool($0.enabled)]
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

    /// `flow_get`: the flow, its sets and its lines with their fields, which wait for Allow and which work now.
    package func get(_ flow: Flow) -> JSONValue {
        let runnable = FlowsCopy.runnable(flow, awaiting: awaiting)
        let lines: [JSONValue] = flow.lines.map { line in
            var object = Self.fields(of: line)
            object["id"] = .string(line.id)
            if let request = requests[FlowLineRef(flow: flow.slug, line: line.id)] {
                object["change_waiting_for_allow"] =
                    request.change.proposed(over: line).map { .object(Self.fields(of: $0)) } ?? "deletion"
            }
            if awaiting.contains(FlowLineRef(flow: flow.slug, line: line.id)) { object["waiting_for_allow"] = true }
            if let retired = line.retiredSetting { object["not_running_because"] = .string(Self.reason(for: retired)) }
            object["active"] = .bool(runnable.line(line.id)?.enabled == true)
            return .object(object)
        }
        let sets: [JSONValue] = flow.sets.map { set in
            [
                "set": .string(set.id), "name": .string(set.name), "about": .string(set.about),
                "enabled": .bool(set.enabled),
            ]
        }
        let answer: JSONValue = [
            "flow": .string(flow.slug),
            "name": .string(flow.name),
            "this_project": .bool(flow.slug == projectFlow?.slug),
            "sets": .array(sets),
            "lines": .array(lines),
        ]
        return withScope(answer, of: flow)
    }

    /// Why a line with `setting` does not run, and what to save instead.
    static func reason(for setting: FlowRetiredSetting) -> String {
        switch setting {
        case .filesChanged:
            "`condition: files-changed` no longer works: agents' hooks have no such check. Use `always`, and have the "
                + "command itself exit 0 when nothing changed."
        case .handTo:
            "`action: hand-to` no longer works: agents' hooks can't hand a reply to a role. Use `reminder` with a text "
                + "that asks for it."
        case .blockOnce:
            "`block: once` no longer works: agents' hooks stop you each time a check fails. Use `always`."
        }
    }

    private static func fields(of line: FlowLine) -> [String: JSONValue] {
        var object: [String: JSONValue] = [:]
        let (header, text) = FlowFile.fields(of: line)
        for (key, value) in header {
            switch key {
            case "enabled": object[key] = .bool(line.enabled)
            case "time-limit": object[key] = .number(Double(value) ?? 0)
            default: object[key] = .string(value)
            }
        }
        if !text.isEmpty { object["text"] = .string(text) }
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

    /// What `flow_line_save` asks to write: the line and the one it replaces, as a change waiting for Allow leaves it;
    /// `nil` for a new line.
    package func line(_ parsed: FlowLineArguments, in flow: Flow) throws(FlowToolArgumentError)
        -> (line: FlowLine, existing: FlowLine?)
    {
        let existing = parsed.id.flatMap(flow.line(_:)).map { line in
            requests[FlowLineRef(flow: flow.slug, line: line.id)]?.change.proposed(over: line) ?? line
        }
        if case .plugin = existing?.kind {
            // Turning a plugin line on links code into projects; that waits for the user's Allow.
            throw FlowToolArgumentError(
                "Plugin lines are changed only by the user, in Settings › Flows: ask the user to do it there."
            )
        }
        let id: String
        if let given = parsed.id {
            guard FlowSlug.isValid(given, reserved: reserved) else {
                throw FlowToolArgumentError("`id` must be kebab-case, such as run-tests.")
            }
            id = given
        } else {
            guard let title = parsed.fields["title"], !title.trimming(.whitespaces).isEmpty else {
                throw FlowToolArgumentError("`title` is required for a new line: its id comes from it.")
            }
            id = FlowSlug.make(
                fromFolded: fold(title),
                taken: Set(flow.lines.map(\.id)),
                fallback: parsed.fields["kind"] ?? "line",
                reserved: reserved
            )
        }
        if let set = parsed.fields["set"], !set.isEmpty, flow.set(set) == nil {
            throw FlowToolArgumentError(
                "Flow \(flow.slug) has no set \(set); flow_get lists its sets, flow_set_save creates one."
            )
        }
        return (try parsed.line(id: id, replacing: existing, reserved: reserved), existing)
    }

    /// The line `flow_line_delete` removes.
    package static func lineToDelete(_ id: String, in flow: Flow) throws(FlowToolArgumentError) -> FlowLine {
        guard let line = flow.line(id) else {
            throw FlowToolArgumentError("Flow \(flow.slug) has no line \(id); flow_get lists its lines.")
        }
        return line
    }

    /// The set `parsed` asks for: `existing` changed, or a new set, on unless it says otherwise.
    package func set(_ parsed: FlowSetArguments, existing: FlowSet?, in flow: Flow) throws(FlowToolArgumentError)
        -> FlowSet
    {
        if let id = parsed.set, !FlowSlug.isValid(id, reserved: reserved) {
            throw FlowToolArgumentError("`set` must be kebab-case, such as planning.")
        }
        guard var set = existing else {
            guard let name = parsed.name else {
                throw FlowToolArgumentError(
                    "`name` is required for a new set: flow \(flow.slug) has no set \(parsed.set ?? "")."
                )
            }
            // Ids lines already name count as taken, so a made-up id does not wake lines up.
            let taken = Set(flow.sets.map(\.id) + flow.lines.compactMap(\.set))
            let id =
                parsed.set ?? FlowSlug.make(fromFolded: fold(name), taken: taken, fallback: "set", reserved: reserved)
            return FlowSet(id: id, name: name, about: parsed.about ?? "", enabled: parsed.enabled ?? true)
        }
        // It starts or stops all the set's lines at once; the user does that, seeing them.
        if let enabled = parsed.enabled, enabled != set.enabled { throw FlowToolArgumentError(Self.setSwitch) }
        set.name = parsed.name ?? set.name
        set.about = parsed.about ?? set.about
        return set
    }

    /// The answer of a save that changes nothing.
    package static func unchanged(flow: String, _ key: String, _ id: String) -> JSONValue {
        .object(["flow": .string(flow), key: .string(id), "note": "Nothing changed."])
    }
}
