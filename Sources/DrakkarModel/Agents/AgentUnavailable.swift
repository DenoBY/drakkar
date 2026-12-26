package enum AgentUnavailable: String, Codable, Sendable, Hashable {
    case notInstalled = "not_installed"
    case notSignedIn = "not_signed_in"
    case tooOld = "too_old"
}
