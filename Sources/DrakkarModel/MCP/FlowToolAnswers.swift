#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What the flow tools answer and check, the same wherever they run: the Mac's window over its flows, and a machine's
/// engine over its copy of them, which only proposes a change for the Mac to take (``waitsForMac``).
package struct FlowToolAnswers: Sendable {
    /// Every flow.
    package var flows: [Flow]
    /// The flow of a project that names none.
    package var defaultFlow: Flow?
    /// The flow of the caller's project; `nil` for the agent of Scratch, which has no project.
    package var projectFlow: Flow?
    /// True for the agent of Scratch.
    package var inScratch: Bool
    /// The lines that wait for the user's Allow.
    package var awaiting: Set<FlowLineRef>
    /// The words no line id or set id may start with.
    package var reserved: [String]
    /// The names of the projects that chose a flow, by its slug; `nil` where they are unknown, which the answers leave
    /// out.
    package var chosenBy: [String: [String]]?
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
        fold: @escaping @Sendable (String) -> String
    ) {
        self.flows = flows
        self.defaultFlow = defaultFlow
        self.projectFlow = projectFlow
        self.inScratch = inScratch
        self.awaiting = awaiting
        self.reserved = reserved
        self.chosenBy = chosenBy
        self.fold = fold
    }

    // MARK: - Texts

    /// Where an agent learns that only the user picks flows for projects.
    package static let choiceNote =
        "Which flow a project uses, and the default flow, only the user changes, in Settings › Flows; "
        + "ask the user to do it there."

    package static let noFlows = "Drakkar has no flows to change."

    /// The answer of a flow tool on a machine the Mac has not sent its flows to yet.
    package static let noCopyYet =
        "Drakkar's flows have not reached this server yet: the user's Mac sends them once it connects. Try again then."

    /// The answer of a change a machine with no Mac keeps for the Mac: nothing changed yet.
    package static let waitsForMac =
        "Not changed yet: you run on a server, and Drakkar changes flows only on the user's Mac. The change waits "
        + "there for the user, who sees it as yours once the Mac connects; flow_get shows the flow as it is until then."

    // MARK: - Reading

    /// `flows_list`: every flow, the default and the caller's project's marked; `project` names that project.
    package func list(project: String?) -> JSONValue {
        let items: [JSONValue] = flows.map { flow in
            withChoices(
                [
                    "flow": .string(flow.slug),
                    "name": .string(flow.name),
                    "default": .bool(flow.slug == defaultFlow?.slug),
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
        var list: [String: JSONValue] = ["flows": .array(items), "note": .string(Self.choiceNote)]
        if let project { list["project"] = .string(project) }
        return .object(list)
    }

    /// `flow_get`: the flow, its sets and its lines with their fields, which wait for Allow and which work now.
    package func get(_ flow: Flow) -> JSONValue {
        let runnable = FlowsCopy.runnable(flow, awaiting: awaiting)
        let lines: [JSONValue] = flow.lines.map { line in
            var object: [String: JSONValue] = ["id": .string(line.id)]
            let (header, text) = FlowFile.fields(of: line)
            for (key, value) in header {
                switch key {
                case "enabled": object[key] = .bool(line.enabled)
                case "time-limit": object[key] = .number(Double(value) ?? 0)
                default: object[key] = .string(value)
                }
            }
            if !text.isEmpty { object["text"] = .string(text) }
            if awaiting.contains(FlowLineRef(flow: flow.slug, line: line.id)) { object["waiting_for_allow"] = true }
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
            "default": .bool(flow.slug == defaultFlow?.slug),
            "this_project": .bool(flow.slug == projectFlow?.slug),
            "sets": .array(sets),
            "lines": .array(lines),
        ]
        return withChoices(answer, of: flow)
    }

    /// `object` with `chosen_by`, the projects that chose `flow`, where they are known.
    private func withChoices(_ object: JSONValue, of flow: Flow) -> JSONValue {
        guard let chosenBy, var fields = object.objectValue else { return object }
        fields["chosen_by"] = .array((chosenBy[flow.slug] ?? []).map(JSONValue.string))
        return .object(fields)
    }

    // MARK: - Checks

    /// The flow named by `reference` (slug, then name in any case), or the caller's project flow for `nil`.
    package func resolve(_ reference: String?) throws(FlowToolArgumentError) -> Flow {
        guard !flows.isEmpty else { throw FlowToolArgumentError(Self.noFlows) }
        guard let reference else {
            guard !inScratch else {
                throw FlowToolArgumentError("You, the agent, are in Scratch, with no flow of your own: name the flow.")
            }
            guard let flow = projectFlow else { throw FlowToolArgumentError(Self.noFlows) }
            return flow
        }
        if let flow = flows.first(where: { $0.slug == reference }) { return flow }
        if let flow = flows.first(where: { $0.name.equalsIgnoringCase(reference) }) {
            return flow
        }
        let names = flows.map { "\($0.slug) (\($0.name))" }.joined(separator: ", ")
        throw FlowToolArgumentError("Drakkar has no flow \(reference). Flows: \(names).")
    }

    /// What `flow_line_save` asks to write: the line and the one it replaces, `nil` for a new line.
    package func line(_ parsed: FlowLineArguments, in flow: Flow) throws(FlowToolArgumentError)
        -> (line: FlowLine, existing: FlowLine?)
    {
        let existing = parsed.id.flatMap(flow.line(_:))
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
        // Turning a set on makes all its lines work at once; the user does that, seeing them.
        if parsed.enabled == true, !set.enabled {
            throw FlowToolArgumentError(
                "Only the user turns a set on, in Settings › Flows: ask the user to do it there."
            )
        }
        set.name = parsed.name ?? set.name
        set.about = parsed.about ?? set.about
        set.enabled = parsed.enabled ?? set.enabled
        return set
    }

    /// The answer of a save that changes nothing.
    package static func unchanged(flow: String, _ key: String, _ id: String) -> JSONValue {
        .object(["flow": .string(flow), key: .string(id), "note": "Nothing changed."])
    }
}
