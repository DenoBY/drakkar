#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A part of the agents' usage the window shows: of the focused agent in the status bar, the account's limits at the
/// bottom of the sidebar.
package enum StatusBarPart: String, Sendable, Hashable, CaseIterable {
    case model, effort, context, limits, cost

    package static let inStatusBar: [StatusBarPart] = [.model, .effort, .context, .cost]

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

/// The parts of the agents' usage the window shows; all but the cost by default.
package struct StatusBarParts: Sendable, Hashable, Codable {
    package var model = true
    package var effort = true
    package var context = true
    package var limits = true
    package var cost = false

    package init() {}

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
