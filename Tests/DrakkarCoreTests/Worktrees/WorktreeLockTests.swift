import DrakkarCore
import Foundation
import Testing

struct WorktreeLockTests {
    @Test("Claude subagent lock with pid and start time")
    func claudeAgent() {
        let lock = WorktreeLock(reason: "claude agent agent-a1b2c3d (pid 4242 start Wed Oct 15 10:00:00 2026)")
        #expect(lock == .claude(holder: .agent, name: "agent-a1b2c3d", pid: 4242, start: "Wed Oct 15 10:00:00 2026"))
    }

    @Test("Claude session lock without a start time, name with spaces")
    func claudeSession() {
        let lock = WorktreeLock(reason: "claude session my feature (pid 7)")
        #expect(lock == .claude(holder: .session, name: "my feature", pid: 7, start: nil))
    }

    @Test("Text that only looks like a Claude lock is another lock")
    func notClaude() {
        #expect(WorktreeLock(reason: "claude agent x (pid abc)") == .other("claude agent x (pid abc)"))
        #expect(WorktreeLock(reason: "claude agent x (pid 12345678901)") == .other("claude agent x (pid 12345678901)"))
        #expect(WorktreeLock(reason: "claude bot x (pid 1)") == .other("claude bot x (pid 1)"))
        #expect(WorktreeLock(reason: "on usb") == .other("on usb"))
    }

    @Test("A bare lock is another lock with no reason")
    func bare() {
        #expect(WorktreeLock(reason: "") == .other(""))
    }

    @Test("Drakkar's own reasons round-trip")
    func drakkar() {
        #expect(WorktreeLock(reason: WorktreeLock.drakkarReason("removing")) == .drakkar("removing"))
        #expect(WorktreeLock(reason: WorktreeLock.drakkarReason("")) == .drakkar(""))
        #expect(WorktreeLock(reason: "drakkarish") == .other("drakkarish"))
    }
}
