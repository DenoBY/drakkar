#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A named list of lines that sets how the agent works in the projects that use it.
package struct Flow: Sendable, Hashable, Identifiable, Codable {
    /// The folder name, a ``FlowSlug``; projects and settings refer to the flow by it.
    package var slug: String
    package var name: String
    /// Lines in the order the user put them.
    package var lines: [FlowLine]
    /// Groups of lines, in the order of `flow.json`.
    package var groups: [FlowGroup]

    package var id: String { slug }

    /// Slug of the empty flow Drakkar creates on first launch.
    package static let firstSlug = "default"
    /// Name of the empty flow Drakkar creates on first launch.
    package static let firstName = "Default"

    package init(slug: String, name: String, lines: [FlowLine] = [], groups: [FlowGroup] = []) {
        self.slug = slug
        self.name = name
        self.lines = lines
        self.groups = groups
    }

    /// Builds a flow from its manifest and the lines read from its folder.
    ///
    /// Lines keep the manifest's order and what it says of them; a line it lists without files is skipped, and files it
    /// does not list come last, by path, so a file added by hand still shows up.
    package init(slug: String, manifest: FlowManifest, lines: [FlowLine]) {
        var left = Dictionary(lines.map { ($0.id, $0) }) { first, _ in first }
        var ordered: [FlowLine] = []
        for item in manifest.items {
            guard var line = left.removeValue(forKey: item.path) else { continue }
            line.title = item.name ?? line.place.name
            line.about = item.about
            line.enabled = item.enabled
            line.group = item.group
            line.lost = item.lost
            line.leftBehind = item.leftBehind
            ordered.append(line)
        }
        ordered += left.values.sorted { $0.id < $1.id }.map { FlowLine($0.place, text: $0.text, files: $0.files) }
        self.init(slug: slug, name: manifest.name, lines: ordered, groups: manifest.groups)
    }

    /// The manifest that stores this flow's name, its lines' order and names, and its groups.
    package var manifest: FlowManifest {
        FlowManifest(name: name, items: lines.map(FlowManifest.Item.init), groups: groups)
    }

    /// The line with `id`.
    package func line(_ id: String) -> FlowLine? {
        lines.first { $0.id == id }
    }

    /// The group with `id`.
    package func group(_ id: String) -> FlowGroup? {
        groups.first { $0.id == id }
    }

    /// Whether `line` does anything: it is on, and so is its group when it has one.
    ///
    /// A line naming a group the flow does not have does nothing: a broken or edited `flow.json` never turns on what
    /// was off.
    package func isActive(_ line: FlowLine) -> Bool {
        guard line.enabled else { return false }
        guard let id = line.group else { return true }
        return group(id)?.enabled == true
    }

    /// The flow with every line that does nothing turned off, for what runs and loads it.
    package var runnable: Flow {
        var flow = self
        flow.lines = lines.map { line in
            var copy = line
            copy.enabled = isActive(line)
            return copy
        }
        return flow
    }

    /// The lines that do something now and did nothing, or were not there, in `previous`.
    ///
    /// A line that starts working without the user's own action must wait for Allow again: this covers its switch, its
    /// group's switch, which group it is in, and the group's entry in `flow.json`.
    package func newlyActive(from previous: Flow) -> [FlowLine] {
        lines.filter { line in
            isActive(line) && !(previous.line(line.id).map(previous.isActive) ?? false)
        }
    }

    /// The lines that do nothing now, only because their group is off, and that were turned on, added, or moved to
    /// another group since `previous`.
    ///
    /// The user turning a group on allows only what the user saw on: a line armed by someone else inside a group that is
    /// off must wait for Allow too, or it would run with its old Allow once the group is turned on. A line that works
    /// both before and now keeps working as allowed.
    package func newlyArmed(from previous: Flow) -> [FlowLine] {
        lines.filter { line in
            guard line.enabled, !isActive(line) else { return false }
            guard let before = previous.line(line.id) else { return true }
            return !before.enabled || before.group != line.group
        }
    }

    /// The lines a change since `previous` made work or armed, in order: what must wait for Allow
    /// again when the change was not the user's own.
    package func needsAllowAgain(from previous: Flow) -> [FlowLine] {
        let ids = Set(newlyActive(from: previous).map(\.id)).union(newlyArmed(from: previous).map(\.id))
        return lines.filter { ids.contains($0.id) }
    }
}

/// A flow file that could not be read; the flow keeps the last good version of it.
package struct FlowIssue: Sendable, Hashable {
    /// The file's path inside the flows folder, such as `default/claude/hooks/gate/hook.json`.
    package var file: String
    /// What is wrong, such as `not UTF-8 text`.
    package var message: String
    /// `file` was read and is in use, only without part of it, such as a symlink in a skill folder,
    /// a bad group in `flow.json` or a line's unknown group; `false` when the flow keeps the last good
    /// version instead.
    package var isSkippedFile: Bool

    package init(file: String, message: String, isSkippedFile: Bool = false) {
        self.file = file
        self.message = message
        self.isSkippedFile = isSkippedFile
    }

    /// A file left out of the folder of line `folder` (`<flow>/<line>`), such as `notes.md (a symlink)`.
    package static func skipped(_ entry: String, in folder: String) -> FlowIssue {
        FlowIssue(file: folder, message: "skipped: \(entry)", isSkippedFile: true)
    }
}

/// Every flow on disk with the files that could not be read.
package struct FlowSnapshot: Sendable, Hashable {
    /// Flows sorted by name.
    package var flows: [Flow]
    package var issues: [FlowIssue]
    /// Lines an agent added, and lines that run something and whose current text the user has not
    /// allowed; none of them works.
    package var awaitingApproval: Set<FlowLineRef>
    /// Who wrote the current text of a line waiting for Allow, a ``FlowChange/mark``: an agent's raw
    /// value, `imported` or `outside`; a waiting line without one has no change Drakkar saw.
    package var changedBy: [FlowLineRef: String]
    /// The agents' changes that wait for the user's Allow, by the line they change.
    package var requests: [FlowLineRef: FlowRequest]

    package init(
        flows: [Flow] = [],
        issues: [FlowIssue] = [],
        awaitingApproval: Set<FlowLineRef> = [],
        changedBy: [FlowLineRef: String] = [:],
        requests: [FlowLineRef: FlowRequest] = [:]
    ) {
        self.flows = flows
        self.issues = issues
        self.awaitingApproval = awaitingApproval
        self.changedBy = changedBy
        self.requests = requests
    }

    /// Whether line `id` of `flow` waits for the user's Allow.
    package func isAwaitingApproval(_ id: String, in flow: String) -> Bool {
        awaitingApproval.contains(FlowLineRef(flow: flow, line: id))
    }

    /// The flow with `slug`.
    package func flow(_ slug: String) -> Flow? {
        flows.first { $0.slug == slug }
    }
}

extension Flow {
    /// This flow, the default one, with `own`, a project's own flow, added after it: what an agent runs in the project.
    ///
    /// Both flows' lines apply, rules of one name stacking. Only two others of one kind and name clash
    /// (``FlowLine/sessionSlot``): there the project's line, while it works, takes the place of this flow's, a line of
    /// one agent only that agent's. The lines come out of their groups, each working as its own flow made it.
    ///
    /// - Parameter own: The project's flow; both flows' lines that may not run should be off already (``runnable``).
    /// - Returns: The flow, named `<this> + <own>`, with `own`'s slug.
    package func adding(_ own: Flow) -> Flow {
        let working = own.lines.filter { $0.enabled && $0.sessionSlot != nil }
        let kept = lines.filter { line in
            !working.contains {
                $0.sessionSlot == line.sessionSlot && ($0.agent == nil || $0.agent == line.agent)
            }
        }
        let stacked = (kept + own.lines).map { line in
            var free = line
            free.group = nil
            return free
        }
        return Flow(slug: own.slug, name: "\(name) + \(own.name)", lines: stacked)
    }

    /// The lines that are on and that `agent` loads, in order: of two of one kind and name, the one made for `agent`
    /// rather than every agent's.
    package func working(for agent: AgentKind) -> [FlowLine] {
        let mine = lines.filter { $0.enabled && $0.isFor(agent) }
        let owned = Set(mine.filter { $0.agent != nil }.compactMap(\.sessionSlot))
        return mine.filter { line in line.agent != nil || !(line.sessionSlot.map(owned.contains) ?? false) }
    }
}

extension Flow {
    package mutating func put(_ line: FlowLine) {
        if let index = lines.firstIndex(where: { $0.id == line.id }) {
            lines[index] = line
        } else {
            lines.append(line)
        }
    }

    package mutating func put(_ group: FlowGroup) {
        if let index = groups.firstIndex(where: { $0.id == group.id }) {
            groups[index] = group
        } else {
            groups.append(group)
        }
    }
}
