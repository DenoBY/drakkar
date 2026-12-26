import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The messages of `message_workspace` on their way between agents and the agents of the workspaces they created, each
/// kept until its reader's agent has it.
struct AgentMail {
    struct Letter {
        let id = UUID()
        let message: WorkspaceMessage
        let childKey: String
        var reader: AgentRequester
        let writerPane: String
        let writerWorkspaceName: String
        var delivery = WorkspaceWork.Report.Delivery.pending
    }

    private(set) var letters: [Letter] = []

    /// How many letters may wait on either side of one workspace: a loop of an agent must not grow them for ever.
    static let limit = 32

    mutating func take(_ letter: Letter) -> Bool {
        guard letters.count(where: { $0.childKey == letter.childKey }) < Self.limit else { return false }
        letters.append(letter)
        return true
    }

    mutating func follow(_ children: [WorkspaceWork.Child], deleted: Set<String>) {
        guard !letters.isEmpty else { return }
        let requesters = Dictionary(children.map { ($0.key, $0.requester) }) { first, _ in first }
        for index in letters.indices {
            guard case .workspace = letters[index].message.sender, let requester = requesters[letters[index].childKey]
            else { continue }
            letters[index].reader = requester
        }
        letters.removeAll { $0.message.sender == .creator && deleted.contains($0.childKey) }
    }

    func pending(for agentID: String, among open: [OpenAgent]) -> [Letter] {
        letters.filter { $0.delivery == .pending && $0.reader.holder(among: open) == agentID }
    }

    mutating func send(_ ids: Set<UUID>, in answer: UUID) {
        for index in letters.indices where ids.contains(letters[index].id) {
            letters[index].delivery = .sending(id: answer)
        }
    }

    mutating func settle(_ answer: UUID, sent: Bool) {
        if sent {
            letters.removeAll { $0.delivery == .sending(id: answer) }
            return
        }
        for index in letters.indices where letters[index].delivery == .sending(id: answer) {
            letters[index].delivery = .pending
        }
    }

    mutating func drop(_ ids: Set<UUID>) {
        letters.removeAll { ids.contains($0.id) }
    }
}
