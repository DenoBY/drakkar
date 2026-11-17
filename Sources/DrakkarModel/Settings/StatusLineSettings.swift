#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What an agent shows under its prompt (Settings › Agents › STATUS LINE); its model and limits are in the window's
/// status bar whatever the mode.
package enum StatusLineMode: String, Sendable, Hashable, Codable, CaseIterable {
    /// The user's own status line from the agent's settings, its output as is.
    case mine
    /// No line.
    case off

    /// The mode a settings file holds, `nil` for a value no version wrote.
    ///
    /// `drakkar`, the line Drakkar once drew under the prompt, reads as Off: the status bar shows the same.
    package init?(stored value: String) {
        if value == "drakkar" {
            self = .off
        } else {
            self.init(rawValue: value)
        }
    }
}

/// A part of the agent's usage in the window's status bar, in the order the bar shows them.
package enum StatusBarPart: String, Sendable, Hashable, CaseIterable {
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

/// The parts of the agent's usage the status bar shows; all but the cost by default.
package struct StatusBarParts: Sendable, Hashable, Codable {
    package var model = true
    package var effort = true
    package var context = true
    package var limits = true
    package var cost = false

    package init() {}

    /// True when the bar shows `part`.
    package func contains(_ part: StatusBarPart) -> Bool {
        self[part]
    }

    package subscript(part: StatusBarPart) -> Bool {
        get {
            switch part {
            case .model: model
            case .effort: effort
            case .context: context
            case .limits: limits
            case .cost: cost
            }
        }
        set {
            switch part {
            case .model: model = newValue
            case .effort: effort = newValue
            case .context: context = newValue
            case .limits: limits = newValue
            case .cost: cost = newValue
            }
        }
    }

    /// Decodes the parts by name; a missing or broken one keeps its default.
    package init(from decoder: any Decoder) throws {
        self.init()
        let values = try decoder.container(keyedBy: AnyKey.self)
        for part in StatusBarPart.allCases {
            if let shown = try? values.decodeIfPresent(Bool.self, forKey: AnyKey(stringValue: part.rawValue)) {
                self[part] = shown
            }
        }
    }

    package func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: AnyKey.self)
        for part in StatusBarPart.allCases {
            try values.encode(self[part], forKey: AnyKey(stringValue: part.rawValue))
        }
    }
}
