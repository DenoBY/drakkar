#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// An agent's change of a flow's line that waits for the user's answer; every line waits, whether it runs something or
/// only tells the agents how to work.
package typealias FlowRequest = AgentRequest<FlowLineChange>

package struct FlowLineChange: AgentRequestChange {
    package enum Kind: Sendable, Hashable, Codable {
        /// The line is new: it is in the flow already, and does not work.
        case add(FlowLine)
        case save(FlowLineEdit)
        case delete
    }

    package var flow: String
    package var line: String
    package var kind: Kind

    package init(flow: String, line: String, kind: Kind) {
        self.flow = flow
        self.line = line
        self.kind = kind
    }

    package var subject: FlowLineRef { FlowLineRef(flow: flow, line: line) }

    package var isAddition: Bool {
        if case .add = kind { true } else { false }
    }

    /// The line it puts in place of `current`; `nil` when it puts none.
    package func proposed(over current: FlowLine) -> FlowLine? {
        guard case .save(let edit) = kind else { return nil }
        return edit.applied(to: current)
    }

    package func verb(over current: FlowLine) -> AgentRequestVerb {
        guard let proposed = proposed(over: current) else { return isAddition ? .add : .remove }
        var switched = current
        switched.enabled = proposed.enabled
        guard switched == proposed else { return .change }
        return proposed.enabled ? .turnOn : .turnOff
    }
}

/// What a change does to a line: only what differs, so a skill's other files are not kept twice.
package struct FlowLineEdit: Sendable, Hashable, Codable {
    package var title: String?
    package var enabled: Bool?
    package var about: String?
    /// The group it goes to; empty for none.
    package var group: String?
    package var text: String?
    /// The files it adds or replaces.
    package var files: [FlowLineFile]
    /// The paths of the files it takes out.
    package var removed: [String]

    /// What makes `current` into `changed`, a line at the same place.
    package init(from current: FlowLine, to changed: FlowLine) {
        title = changed.title == current.title ? nil : changed.title
        enabled = changed.enabled == current.enabled ? nil : changed.enabled
        about = changed.about == current.about ? nil : changed.about
        group = changed.group == current.group ? nil : changed.group ?? ""
        text = changed.text == current.text ? nil : changed.text
        files = changed.files.filter { !current.files.contains($0) }
        removed = current.files.map(\.path).filter { changed.file($0) == nil }
    }

    package func applied(to line: FlowLine) -> FlowLine {
        var line = line
        line.title = title ?? line.title
        line.enabled = enabled ?? line.enabled
        line.about = about ?? line.about
        if let group { line.group = group.isEmpty ? nil : group }
        line.text = text ?? line.text
        line.files.removeAll { removed.contains($0.path) }
        for file in files { line.put(file) }
        return line
    }
}
