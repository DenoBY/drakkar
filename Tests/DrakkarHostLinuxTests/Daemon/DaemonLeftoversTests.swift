import Testing

@testable import DrakkarHostLinux

@Suite("What a daemon killed for not answering leaves")
struct DaemonLeftoversTests {
    private typealias Process = DaemonLeftovers.Process

    @Test("Its descendants in its session go with their groups; a session, an automation run and their programs stay")
    func descendantsInItsSession() {
        let processes = [
            Process(pid: 1, parent: 0, group: 1, session: 1),
            Process(pid: 100, parent: 1, group: 100, session: 100),
            // Its gateway's server, a setup in a group of its own with its child, git in its own group.
            Process(pid: 110, parent: 100, group: 110, session: 100),
            Process(pid: 120, parent: 100, group: 120, session: 100),
            Process(pid: 121, parent: 120, group: 120, session: 100),
            Process(pid: 130, parent: 100, group: 100, session: 100),
            // A session and the agent it runs; an automation run.
            Process(pid: 200, parent: 100, group: 200, session: 200),
            Process(pid: 201, parent: 200, group: 201, session: 201),
            Process(pid: 300, parent: 100, group: 300, session: 300),
            // A server the setup started, whose shell ended: it went to init, in the setup's group.
            Process(pid: 122, parent: 1, group: 120, session: 100),
            // Another program of the user's.
            Process(pid: 400, parent: 1, group: 400, session: 400),
        ]
        let leftovers = DaemonLeftovers(of: 100, among: processes)
        #expect(leftovers.processes == [110, 120, 121, 130])
        #expect(leftovers.groups == [100, 110, 120])
    }

    @Test("A daemon that does not lead its group, started from a shell, leaves that group alone")
    func groupItDoesNotLead() {
        let processes = [
            Process(pid: 50, parent: 1, group: 50, session: 50),
            Process(pid: 100, parent: 50, group: 50, session: 50),
            Process(pid: 130, parent: 100, group: 50, session: 50),
        ]
        let leftovers = DaemonLeftovers(of: 100, among: processes)
        #expect(leftovers.processes == [130])
        #expect(leftovers.groups.isEmpty)
    }

    @Test("A daemon already gone leaves nothing to find")
    func goneDaemon() {
        let leftovers = DaemonLeftovers(of: 100, among: [Process(pid: 130, parent: 100, group: 100, session: 100)])
        #expect(leftovers.processes.isEmpty)
        #expect(leftovers.groups.isEmpty)
    }
}
