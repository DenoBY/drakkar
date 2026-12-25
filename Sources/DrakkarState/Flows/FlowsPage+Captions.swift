import DrakkarModel
import DrakkarServices
import Foundation

/// A row of properties on the right of Settings › Flows for the selected line.
package enum FlowPaneRow: Sendable, Hashable {
    /// What the line is, with the path of its file.
    case kind
    case set
}

/// The muted line under a control on the right of Settings › Flows.
package struct FlowCaption: Sendable, Hashable {
    /// A part of the line, joined to the next by ` · `.
    package struct Part: Sendable, Hashable {
        package var text: String
        /// True for the agent's own words (an event, a matcher), shown monospaced.
        package var isTechnical: Bool

        package init(text: String, isTechnical: Bool) {
            self.text = text
            self.isTechnical = isTechnical
        }
    }

    package var parts: [Part]

    package init(parts: [Part]) {
        self.parts = parts
    }

    /// The line as plain text.
    package var text: String { parts.map(\.text).joined(separator: " · ") }

    /// A line of plain words.
    package static func words(_ text: String) -> FlowCaption {
        FlowCaption(parts: [Part(text: text, isTechnical: false)])
    }

    /// A line of the agent's own words.
    package static func technical(_ text: String) -> FlowCaption {
        FlowCaption(parts: [Part(text: text, isTechnical: true)])
    }
}

extension FlowsPage {
    package static func kindLabel(of line: FlowLine) -> String {
        kindLabel(of: line.kind)
    }

    package static func kindLabel(of kind: FlowPlace.Kind) -> String {
        switch kind {
        case .rule: "Rule"
        case .skill: "Skill"
        case .subagent: "Subagent"
        case .hook: "Hook"
        }
    }

    /// The path of the line's file or folder in its flow's folder, after its kind: `rules/tone.md`,
    /// `claude/hooks/gate/`.
    package static func path(of line: FlowLine) -> String {
        line.isFolder ? line.id + "/" : line.id
    }

    /// What the line had that no agent has, for one that came over off; `nil` for any other.
    ///
    /// Turning it on takes it as it is.
    package static func lostNote(of line: FlowLine, dialect: any FlowDialect) -> String? {
        guard !line.enabled else { return nil }
        let agent = (line.agent ?? dialect.agent).displayName
        return switch line.lost {
        case .filesChanged:
            "Turned off: it ran only when files changed, and \(agent) has no such hook. Turned on, it runs before every "
                + "reply ends."
        case .handTo:
            "Turned off: it handed the reply to a subagent, and \(agent) can’t do that by itself. Turned on, it only "
                + "reminds the agent to."
        case .blockOnce:
            "Turned off: it stopped the agent once for each objection, and \(agent) has no such setting. Turned on, each "
                + "failure stops the agent."
        case .plugin:
            "Turned off: flows no longer load plugins. \(agent) installs them itself: \(agent.lowercased()) plugin."
        case .unanswered: "Turned off: an agent added it, and it was not answered before the flow became files."
        case .unreadable: "Turned off: its file could not be read. The text is as it was."
        case nil: nil
        }
    }

    /// The property rows the right of the page shows for a line, in order.
    package static let paneRows: [FlowPaneRow] = [.kind, .set]

    /// The muted line under `row` of `line`; `nil` for a row without one.
    ///
    /// The set row's caption, `the set is off`, shows only for a line in a set that is off.
    package static func caption(for row: FlowPaneRow, of line: FlowLine, in flow: Flow) -> FlowCaption? {
        switch row {
        case .kind:
            let events = hookEvents(of: line)
            return events.isEmpty ? nil : .technical(events.joined(separator: ", "))
        case .set:
            guard let group = line.group, flow.group(group)?.enabled == false else { return nil }
            return .words("the set is off")
        }
    }

    /// The events a hook runs at with their matchers, as its file has them: `PreToolUse · Edit|Write`; empty for a line
    /// of another kind.
    package static func hookEvents(of line: FlowLine) -> [String] {
        guard line.kind == .hook, let events = try? FlowFile.hooks(in: line.text).events else { return [] }
        return events.keys.sorted().flatMap { event -> [String] in
            let matchers = events[event]?.arrayValue?.map { $0["matcher"]?.stringValue ?? "" } ?? [""]
            return matchers.map { $0.isEmpty ? event : "\(event) · \($0)" }
        }
    }

    // MARK: - Editor

    /// What the editor of an empty line shows in grey: `What the agent should always keep in mind`.
    package static func placeholder(of line: FlowLine) -> String {
        line.kind == .rule ? "What the agent should always keep in mind" : ""
    }

    /// Whether the line's own text reads as prose, with the Markdown preview in its editor.
    package static func hasMarkdownPreview(_ line: FlowLine) -> Bool {
        line.kind != .hook
    }

    /// The text of a file of a line's folder for the editor; `nil` when it can't be shown, not UTF-8
    /// or binary, so it is read only.
    package static func editorText(of file: FlowLineFile) -> String? {
        guard !file.data.contains(0), let text = String(data: file.data, encoding: .utf8) else { return nil }
        return text
    }
}
