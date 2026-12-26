#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A file of the user's instructions of an agent as the Mac has it.
package struct AgentInstructionFile: Codable, Hashable, Sendable {
    /// The path relative to the agent's own folder, or to the home for what the agent reads there, `/` between its
    /// parts.
    package var path: String
    /// The SHA-256 of its bytes, lowercase hex.
    package var sha256: String
    /// Whether it runs, such as a skill's script.
    package var executable: Bool
    /// Its bytes; `nil` when the machine has them already, by the hash its list gave.
    package var content: Data?

    package init(path: String, sha256: String, executable: Bool, content: Data? = nil) {
        self.path = path
        self.sha256 = sha256
        self.executable = executable
        self.content = content
    }
}
