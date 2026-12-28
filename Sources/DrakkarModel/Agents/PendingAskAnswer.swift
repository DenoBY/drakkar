package enum PendingAskAnswer: Codable, Hashable, Sendable {
    case allow
    case allowSuggested(id: String)
    case deny
    case denySaying(String)
    /// One reply to each question, in their order.
    case replies([Reply])
    case startPlan(mode: AgentPermissionMode.Name?)
    case changePlan(String)

    package struct Reply: Codable, Hashable, Sendable {
        /// Places in the question's options: a list may carry their titles cut.
        package var options: [Int]
        package var text: String?

        package init(options: [Int] = [], text: String? = nil) {
            self.options = options
            self.text = text
        }
    }

    /// Which answer it is; one this build does not know still decodes.
    package struct Kind: RawRepresentable, Codable, Hashable, Sendable {
        package let rawValue: String

        package init(rawValue: String) {
            self.rawValue = rawValue
        }

        package static let allow = Kind(rawValue: "allow")
        package static let allowSuggested = Kind(rawValue: "allowSuggested")
        package static let deny = Kind(rawValue: "deny")
        package static let denySaying = Kind(rawValue: "denySaying")
        package static let replies = Kind(rawValue: "replies")
        package static let startPlan = Kind(rawValue: "startPlan")
        package static let changePlan = Kind(rawValue: "changePlan")

        /// Whether the agent goes on to do what it asked for, which the user must have seen whole.
        package var approves: Bool { [.allow, .allowSuggested, .startPlan].contains(self) }
    }

    package var kind: Kind {
        switch self {
        case .allow: .allow
        case .allowSuggested: .allowSuggested
        case .deny: .deny
        case .denySaying: .denySaying
        case .replies: .replies
        case .startPlan: .startPlan
        case .changePlan: .changePlan
        }
    }
}
