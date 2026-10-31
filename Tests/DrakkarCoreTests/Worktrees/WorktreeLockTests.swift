import DrakkarCore
import Foundation
import Testing

struct WorktreeLockTests {
    private let agents = TestAgents.registry

    @Test("An agent's own lock is read by its adapter")
    func agentLock() {
        let lock = WorktreeLock(reason: "claude session my feature (pid 7)", agents: agents)
        #expect(lock == .agentLock(AgentLock(agent: .claude, holder: .session, name: "my feature", pid: 7, start: nil)))
    }

    @Test("Without an adapter that reads it, an agent's lock is another lock")
    func noAdapter() {
        let reason = "claude agent agent-a1b2c3d (pid 4242)"
        #expect(WorktreeLock(reason: reason, agents: AgentRegistry([])) == .other(reason))
        #expect(WorktreeLock(reason: "on usb", agents: agents) == .other("on usb"))
    }

    @Test("A bare lock is another lock with no reason")
    func bare() {
        #expect(WorktreeLock(reason: "", agents: agents) == .other(""))
    }

    @Test("Drakkar's own reasons round-trip")
    func drakkar() {
        #expect(WorktreeLock(reason: WorktreeLock.drakkarReason("removing"), agents: agents) == .drakkar("removing"))
        #expect(WorktreeLock(reason: WorktreeLock.drakkarReason(""), agents: agents) == .drakkar(""))
        #expect(WorktreeLock(reason: "drakkarish", agents: agents) == .other("drakkarish"))
    }
}
