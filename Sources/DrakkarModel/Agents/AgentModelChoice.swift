/// The model work given to an agent runs on, as the settings offer it.
package enum AgentModelChoice: String, Sendable, Hashable, CaseIterable, Codable {
    case sameAsMain = "same-as-main"
    case opus, sonnet, haiku

    package var label: String {
        switch self {
        case .sameAsMain: "Same as main"
        case .opus: "Opus"
        case .sonnet: "Sonnet"
        case .haiku: "Haiku"
        }
    }
}
