#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Runs an agent without a terminal and removes what its sessions left.
package protocol AgentHeadlessRunning: Sendable {
    func runHeadless(_ request: AgentHeadlessRequest) -> AsyncThrowingStream<AgentHeadlessEvent, any Error>
    func removeHeadlessSession(_ sessionID: String, ranIn folder: URL, environment: [String: String]) async
}
