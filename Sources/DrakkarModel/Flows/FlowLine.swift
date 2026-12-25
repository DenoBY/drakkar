#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// One line of a flow: a rule, a skill, a subagent or hooks, in the agent's own files, with what `flow.json` says of it.
package struct FlowLine: Sendable, Hashable, Identifiable, Codable {
    package var place: FlowPlace
    /// Its name for people, from `flow.json`; the file's name when that has none.
    package var title: String
    /// A disabled line stays in the flow but does nothing.
    package var enabled: Bool
    /// The id of the ``FlowGroup`` the line is in, `nil` for none.
    package var group: String?
    /// One line on what the line does, shown under its name; empty for none.
    ///
    /// Not part of ``approvalText(inFlow:loading:)``: like the title, it changes what the user reads, not what runs.
    package var about: String
    /// The file that holds it, as it is on disk: the rule, `SKILL.md`, the subagent's file, `hook.json`.
    package var text: String
    /// The other files of its folder, sorted by path; empty for a line that is one file.
    package var files: [FlowLineFile]
    /// What the line had before flows were folders of the agents' own files and no agent has; the line came over off.
    package var lost: FlowLoss?
    /// The hidden files and links of its folder, such as `.env`, `notes (a link)`, that stayed in the history only.
    ///
    /// They did not come over from the format before; the user dismissing the note clears it.
    package var leftBehind: [String]?

    package init(
        _ place: FlowPlace,
        title: String? = nil,
        enabled: Bool = true,
        group: String? = nil,
        about: String = "",
        text: String,
        files: [FlowLineFile] = [],
        lost: FlowLoss? = nil,
        leftBehind: [String]? = nil
    ) {
        self.place = place
        self.title = title ?? place.name
        self.enabled = enabled
        self.group = group
        self.about = about
        self.text = text
        self.files = files
        self.lost = lost
        self.leftBehind = leftBehind
    }

    /// The path of its file or folder in the flow's folder: `rules/tone.md`, `claude/hooks/gate`.
    package var id: String { place.path }
    package var kind: FlowPlace.Kind { place.kind }
    package var agent: AgentKind? { place.agent }
    /// Whether it is a folder, with files next to the one that holds its text.
    package var isFolder: Bool { place.kind.mainFile != nil }

    /// Whether the line works for `agent`: it is that agent's, or every agent's.
    package func isFor(_ agent: AgentKind) -> Bool {
        place.agent == nil || place.agent == agent
    }

    /// What only one line of an agent's session has, its kind and name; `nil` for a rule, which stacks with another of
    /// its name.
    package var sessionSlot: String? {
        kind == .rule ? nil : "\(kind.rawValue):\(place.name)"
    }

    package func file(_ path: String) -> FlowLineFile? {
        files.first { $0.path == path }
    }

    package mutating func put(_ file: FlowLineFile) {
        files = (files.filter { $0.path != file.path } + [file]).sorted { $0.path < $1.path }
    }
}

/// A file of a line's folder besides the one that holds its text: a script, a template, a reference.
package struct FlowLineFile: Sendable, Hashable, Codable {
    /// The path inside the line's folder, such as `scripts/collect.sh`.
    package var path: String
    package var data: Data
    /// The SHA-256 of `data` in hex; the line's approval covers it.
    package var digest: String
    /// Whether the file has an execute permission, so it can be run as it is.
    package var executable: Bool

    package init(path: String, data: Data, digest: String, executable: Bool = false) {
        self.path = path
        self.data = data
        self.digest = digest
        self.executable = executable
    }

    /// A file as Drakkar writes it: one that starts with `#!` is a program, so it can be run as it is.
    package init(path: String, data: Data, executable: Bool = false) {
        self.init(
            path: path,
            data: data,
            digest: SHA256Digest.hex(of: data),
            executable: executable || data.starts(with: Data("#!".utf8))
        )
    }

    /// Whether `path` stays inside the line's folder, is not hidden and is not `mainFile` in any case, which a disk that
    /// ignores case would write over the line's own text.
    package static func isSafe(_ path: String, besides mainFile: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return !path.hasPrefix("/") && !parts.isEmpty
            && parts.allSatisfy { !$0.isEmpty && !$0.hasPrefix(".") }
            && !path.equalsIgnoringCase(mainFile)
    }
}

/// Why a line came off from the format flows had before they were folders of the agents' own files.
///
/// The user turning the line on takes it as it is now, and this goes.
package enum FlowLoss: String, Sendable, Hashable, Codable, CaseIterable {
    /// It ran only when the reply changed files.
    case filesChanged = "files-changed"
    /// It handed the reply to a subagent by itself.
    case handTo = "hand-to"
    /// It stopped the agent once for each objection.
    case blockOnce = "block-once"
    /// It loaded an imported plugin.
    case plugin
    /// An agent added it, and the user had not answered.
    case unanswered
    /// Its file did not read.
    case unreadable
}
