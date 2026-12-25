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
    /// Sets of lines, in the order of `flow.json`.
    package var sets: [FlowSet]
    /// The set folder each line's file or skill folder is in, by line id; a line not here is at the
    /// root of the flow's folder.
    ///
    /// Where a line is on disk, not what set it is in: ``FlowLine/set`` is, and Drakkar moves a line
    /// into the folder of its set when it writes the line.
    package var folders: [String: String]

    package var id: String { slug }

    /// Slug of the empty flow Drakkar creates on first launch.
    package static let firstSlug = "default"
    /// Name of the empty flow Drakkar creates on first launch.
    package static let firstName = "Default"

    package init(
        slug: String,
        name: String,
        lines: [FlowLine] = [],
        sets: [FlowSet] = [],
        folders: [String: String] = [:]
    ) {
        self.slug = slug
        self.name = name
        self.lines = lines
        self.sets = sets
        self.folders = folders
    }

    /// Builds a flow from its manifest and the lines read from its folder.
    ///
    /// Lines keep the manifest's order; ids the manifest lists without a file are skipped, and files
    /// it does not list come last, by id, so a file added by hand still shows up. `folders` is where
    /// each line was found, as in ``folders``.
    package init(slug: String, manifest: FlowManifest, lines: [FlowLine], folders: [String: String] = [:]) {
        let byID = Dictionary(lines.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var ordered: [FlowLine] = []
        var placed: Set<String> = []
        for id in manifest.lines where !placed.contains(id) {
            guard let line = byID[id] else { continue }
            ordered.append(line)
            placed.insert(id)
        }
        ordered += lines.filter { !placed.contains($0.id) }.sorted { $0.id < $1.id }
        self.init(slug: slug, name: manifest.name, lines: ordered, sets: manifest.sets, folders: folders)
    }

    /// The manifest that stores this flow's name, line order and sets.
    package var manifest: FlowManifest {
        FlowManifest(name: name, lines: lines.map(\.id), sets: sets)
    }

    /// The line with `id`.
    package func line(_ id: String) -> FlowLine? {
        lines.first { $0.id == id }
    }

    /// The set with `id`.
    package func set(_ id: String) -> FlowSet? {
        sets.first { $0.id == id }
    }

    /// The path of the file or skill folder of `line` inside the flow's folder, as it is on disk:
    /// `plan-gate.md`, `planning/plan-gate.md`, `planning/plan`.
    package func itemPath(of line: FlowLine) -> String {
        let name: String
        if case .skill(let skill) = line.kind, skill.isFolder {
            name = line.id
        } else {
            name = FlowFile.fileName(of: line.id)
        }
        return folders[line.id].map { "\($0)/\(name)" } ?? name
    }

    /// The path of the file holding the text of `line` inside the flow's folder: `plan-gate.md`,
    /// `planning/plan/SKILL.md`.
    package func filePath(of line: FlowLine) -> String {
        guard case .skill(let skill) = line.kind, skill.isFolder else { return itemPath(of: line) }
        return "\(itemPath(of: line))/\(FlowFile.skillFileName)"
    }

    // MARK: - Sets

    /// The id of the set `line` is in, `nil` for none; the only way to tell what a set holds.
    ///
    /// A "when the role finishes" line is in the set of its role.
    package func setOf(_ line: FlowLine) -> String? {
        if case .roleDone(let done) = line.kind {
            return role(of: done)?.set
        }
        return line.set
    }

    /// Whether `line` does anything: it is on, and so is its set when it has one.
    ///
    /// A line with a setting no agent has does nothing (``FlowLine/retiredSetting``).
    /// A line naming a set the flow does not have does nothing: a broken or edited `flow.json` never
    /// turns on what was off. A "when the role finishes" line works only while its role does.
    package func isActive(_ line: FlowLine) -> Bool {
        guard line.enabled, line.retiredSetting == nil else { return false }
        if case .roleDone(let done) = line.kind {
            guard let role = role(of: done) else { return false }
            return isActive(role)
        }
        guard let id = line.set else { return true }
        return set(id)?.enabled == true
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
    /// A line that starts working without the user's own action must wait for Allow again: this
    /// covers its switch, its set's switch, its `set` key, the set's entry in `flow.json`, and for a
    /// "when the role finishes" line its role.
    package func newlyActive(from previous: Flow) -> [FlowLine] {
        lines.filter { line in
            isActive(line) && !(previous.line(line.id).map(previous.isActive) ?? false)
        }
    }

    /// Whether `line` would work if every set were on: it is on, and for a "when the role
    /// finishes" line so is its role.
    package func isArmed(_ line: FlowLine) -> Bool {
        guard line.enabled, line.retiredSetting == nil else { return false }
        if case .roleDone(let done) = line.kind {
            return role(of: done)?.enabled == true
        }
        return true
    }

    /// The lines that do nothing now, only because their set is off, and that were turned on,
    /// added, or moved to another set since `previous`.
    ///
    /// The user turning a set on allows only what the user saw on: a line armed by someone else
    /// inside a set that is off must wait for Allow too, or it would run with its old Allow once
    /// the set is turned on. A line that works both before and now keeps working as allowed.
    package func newlyArmed(from previous: Flow) -> [FlowLine] {
        lines.filter { line in
            guard isArmed(line), !isActive(line) else { return false }
            guard let before = previous.line(line.id) else { return true }
            return !previous.isArmed(before) || previous.setOf(before) != setOf(line)
        }
    }

    /// The lines a change since `previous` made work or armed, in order: what must wait for Allow
    /// again when the change was not the user's own.
    package func needsAllowAgain(from previous: Flow) -> [FlowLine] {
        let ids = Set(newlyActive(from: previous).map(\.id)).union(newlyArmed(from: previous).map(\.id))
        return lines.filter { ids.contains($0.id) }
    }

    private func role(of done: FlowRoleDone) -> FlowLine? {
        guard let role = line(done.role), case .role = role.kind else { return nil }
        return role
    }
}

/// The contents of a flow's `flow.json`: its name, the order of its lines and its sets.
package struct FlowManifest: Sendable, Hashable {
    package var name: String
    /// Line ids in order.
    package var lines: [String]
    package var sets: [FlowSet]
    /// The keys of `flow.json` this Drakkar does not know, written back as they were.
    package var otherFields: [String: JSONValue] = [:]

    package init(name: String, lines: [String] = [], sets: [FlowSet] = []) {
        self.name = name
        self.lines = lines
        self.sets = sets
    }
}

/// A flow file that could not be read; the flow keeps the last good version of it.
package struct FlowIssue: Sendable, Hashable {
    /// The file's path inside the flows folder, such as `default/reviewer.md`.
    package var file: String
    /// What is wrong, such as `unknown model "opuss"`.
    package var message: String
    /// `file` was read and is in use, only without part of it, such as a symlink in a skill folder,
    /// a bad set in `flow.json` or a line's unknown set; `false` when the flow keeps the last good
    /// version instead.
    package var isSkippedFile: Bool

    package init(file: String, message: String, isSkippedFile: Bool = false) {
        self.file = file
        self.message = message
        self.isSkippedFile = isSkippedFile
    }

    /// A file left out of the skill folder `folder` (`<flow>/<id>`), such as `notes.md (a symlink)`.
    package static func skipped(_ entry: String, inSkill folder: String) -> FlowIssue {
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
    /// Both flows' lines apply, rules, checks and hooks of each stacking. Only two lines of one name clash, two skills,
    /// two roles or two that run at a hook event (``FlowLine/sessionSlot``): there the project's line, while it works,
    /// takes the place of this flow's. The lines come out of their sets, each working as its own flow made it.
    ///
    /// - Parameter own: The project's flow; both flows' lines that may not run should be off already (``runnable``).
    /// - Returns: The flow, named `<this> + <own>`, with `own`'s slug.
    package func adding(_ own: Flow) -> Flow {
        let taken = Set(own.lines.filter(\.enabled).compactMap(\.sessionSlot))
        let kept = lines.filter { line in line.sessionSlot.map { !taken.contains($0) } ?? true }
        let stacked = (kept + own.lines).map { line in
            var free = line
            free.set = nil
            return free
        }
        return Flow(slug: own.slug, name: "\(name) + \(own.name)", lines: stacked)
    }

    /// The flow a set exports as: the lines of set `id` (``setOf(_:)``), out of any set, as their
    /// own switches say whether the set is on or off; named after the set, with its id as the slug.
    ///
    /// - Parameter id: The set; lines waiting for Allow should be disabled already.
    /// - Returns: The flow, `nil` when this flow has no set `id`.
    package func part(ofSet id: String) -> Flow? {
        guard let set = self.set(id) else { return nil }
        let lines = self.lines.filter { setOf($0) == id }.map { line in
            var free = line
            free.set = nil
            return free
        }
        // A "when the role finishes" line of a role that is off still does nothing.
        return Flow(slug: id, name: set.name, lines: lines).runnable
    }
}
