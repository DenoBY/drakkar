import Foundation

/// What an agent shows under its prompt (Settings › Agents › STATUS LINE).
package enum StatusLineMode: String, Sendable, Hashable, Codable, CaseIterable {
    /// The line Drakkar renders from the parts the user ticked.
    case drakkar
    /// The user's own status line from the agent's settings, its output as is.
    case mine
    /// No line.
    case off
}

/// A part of Drakkar's status line, in the order the line shows them.
package enum StatusLineSegment: String, Sendable, Hashable, CaseIterable {
    case model, effort, context, limits, cost

    /// The checkbox label in Settings.
    package var label: String {
        switch self {
        case .model: "Model"
        case .effort: "Effort"
        case .context: "Context"
        case .limits: "5h / week limits"
        case .cost: "Cost"
        }
    }
}

/// The parts Drakkar's status line shows; all but the cost by default.
package struct StatusLineSegments: Sendable, Hashable, Codable {
    package var model = true
    package var effort = true
    package var context = true
    package var limits = true
    package var cost = false

    package init() {}

    /// True when the line shows `segment`.
    package func contains(_ segment: StatusLineSegment) -> Bool {
        self[segment]
    }

    package subscript(segment: StatusLineSegment) -> Bool {
        get {
            switch segment {
            case .model: model
            case .effort: effort
            case .context: context
            case .limits: limits
            case .cost: cost
            }
        }
        set {
            switch segment {
            case .model: model = newValue
            case .effort: effort = newValue
            case .context: context = newValue
            case .limits: limits = newValue
            case .cost: cost = newValue
            }
        }
    }

    private struct Key: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }

        init(stringValue: String) {
            self.stringValue = stringValue
        }

        init?(intValue: Int) {
            nil
        }
    }

    /// Decodes the parts by name; a missing or broken one keeps its default.
    package init(from decoder: any Decoder) throws {
        self.init()
        let values = try decoder.container(keyedBy: Key.self)
        for segment in StatusLineSegment.allCases {
            if let shown = try? values.decodeIfPresent(Bool.self, forKey: Key(stringValue: segment.rawValue)) {
                self[segment] = shown
            }
        }
    }

    package func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: Key.self)
        for segment in StatusLineSegment.allCases {
            try values.encode(self[segment], forKey: Key(stringValue: segment.rawValue))
        }
    }
}

extension Settings {
    /// Returns the status line mode in effect.
    ///
    /// The one chosen, else Mine when the user has a line of their own and Drakkar otherwise.
    /// Mine without one of the user's falls back to Drakkar, as the proxy does.
    ///
    /// - Parameters:
    ///   - agent: The agent whose line it is.
    ///   - userHasOwn: Whether the agent's settings name a status line command of the user's.
    /// - Returns: The mode the proxy follows.
    package func statusLineMode(of agent: AgentKind, userHasOwn: Bool) -> StatusLineMode {
        switch statusLines[agent] {
        case .drakkar: .drakkar
        case .off: .off
        case .mine: userHasOwn ? .mine : .drakkar
        case nil: userHasOwn ? .mine : .drakkar
        }
    }
}
