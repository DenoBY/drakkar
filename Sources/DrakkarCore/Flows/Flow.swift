import Foundation

/// A named set of lines that sets how claude works in the projects that use it.
package struct Flow: Sendable, Hashable, Identifiable {
    /// The folder name, a ``FlowSlug``; projects and settings refer to the flow by it.
    package var slug: String
    package var name: String
    /// Lines in the order the user put them.
    package var lines: [FlowLine]

    package var id: String { slug }

    /// Slug of the empty flow Drakkar creates on first launch.
    package static let firstSlug = "default"
    /// Name of the empty flow Drakkar creates on first launch.
    package static let firstName = "Default"

    package init(slug: String, name: String, lines: [FlowLine] = []) {
        self.slug = slug
        self.name = name
        self.lines = lines
    }

    /// Builds a flow from its manifest and the lines read from its folder.
    ///
    /// Lines keep the manifest's order; ids the manifest lists without a file are skipped, and files
    /// it does not list come last, by id, so a file added by hand still shows up.
    package init(slug: String, manifest: FlowManifest, lines: [FlowLine]) {
        let byID = Dictionary(lines.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var ordered: [FlowLine] = []
        var placed: Set<String> = []
        for id in manifest.lines where !placed.contains(id) {
            guard let line = byID[id] else { continue }
            ordered.append(line)
            placed.insert(id)
        }
        ordered += lines.filter { !placed.contains($0.id) }.sorted { $0.id < $1.id }
        self.init(slug: slug, name: manifest.name, lines: ordered)
    }

    /// The manifest that stores this flow's name and line order.
    package var manifest: FlowManifest {
        FlowManifest(name: name, lines: lines.map(\.id))
    }

    /// The line with `id`.
    package func line(_ id: String) -> FlowLine? {
        lines.first { $0.id == id }
    }
}

/// The contents of a flow's `flow.json`: its name and the order of its lines.
package struct FlowManifest: Sendable, Hashable {
    package var name: String
    /// Line ids in order.
    package var lines: [String]

    package init(name: String, lines: [String] = []) {
        self.name = name
        self.lines = lines
    }
}

/// A flow file that could not be read; the flow keeps the last good version of it.
package struct FlowIssue: Sendable, Hashable {
    /// The file's path inside the flows folder, such as `default/reviewer.md`.
    package var file: String
    /// What is wrong, such as `unknown model "opuss"`.
    package var message: String
    /// The line `file` belongs to was read and is in use, only without part of its folder, such as
    /// a symlink in a skill folder; `false` when the flow keeps the last good version instead.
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
    /// Lines that run something and whose current text the user has not allowed; Drakkar does not
    /// run them.
    package var awaitingApproval: Set<FlowLineRef>
    /// Who wrote the current text of a line waiting for Allow, a ``FlowChange/mark``: an agent such as
    /// `claude`, `imported` or `outside`; a waiting line without one has no change Drakkar saw.
    package var changedBy: [FlowLineRef: String]

    package init(
        flows: [Flow] = [],
        issues: [FlowIssue] = [],
        awaitingApproval: Set<FlowLineRef> = [],
        changedBy: [FlowLineRef: String] = [:]
    ) {
        self.flows = flows
        self.issues = issues
        self.awaitingApproval = awaitingApproval
        self.changedBy = changedBy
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
