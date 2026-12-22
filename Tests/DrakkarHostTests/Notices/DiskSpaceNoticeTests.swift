import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

@Suite("The machine's notice of a nearly full disk")
struct DiskSpaceNoticeTests {
    private let gib: Int64 = 1 << 30

    private func engine() -> HostEngine {
        HostEngine.userMacForTests(
            identity: HostEngine.Identity(hostId: HostID(rawValue: UUID().uuidString), build: "test-build"),
            platform: InProcessHost.systemPlatform,
            storage: .inMemory,
            adapters: HostAgentAdapters(
                [ClaudeHostAdapter(folders: InProcessHost.noClaude)],
                registry: AgentRegistry([])
            )
        )
    }

    private func standing(_ engine: HostEngine) async -> [HostNotice] {
        await engine.notices.page(after: nil).notices
    }

    @Test("Under 2 GiB the disk is low; it is fine again only above 3 GiB, so the line does not flap the notice")
    func threshold() {
        #expect(!DiskSpace.isLow(free: 2 * gib, wasLow: false))
        #expect(DiskSpace.isLow(free: 2 * gib - 1, wasLow: false))
        #expect(DiskSpace.isLow(free: 3 * gib, wasLow: true))
        #expect(!DiskSpace.isLow(free: 3 * gib + 1, wasLow: true))
    }

    @Test("A low disk posts the machine's notice once; room again dismisses it")
    func postsAndDismisses() async {
        let engine = engine()
        var low = await engine.noteDiskSpace(free: gib, wasLow: nil)
        #expect(low)
        let notices = await standing(engine)
        #expect(notices.map(\.trouble) == [.diskSpace])
        #expect(notices.first?.kind == .machine)
        low = await engine.noteDiskSpace(free: gib / 2, wasLow: low)
        #expect(await standing(engine).count == 1)
        low = await engine.noteDiskSpace(free: 5 * gib, wasLow: low)
        #expect(!low)
        #expect(await standing(engine).isEmpty)
    }

    @Test("A notice the user dismissed is not posted again while the disk stays low")
    func dismissedStaysDismissed() async {
        let engine = engine()
        let low = await engine.noteDiskSpace(free: gib, wasLow: nil)
        await engine.dismissNotice(subject: HostNotice.subject(of: .diskSpace))
        #expect(await engine.noteDiskSpace(free: gib, wasLow: low))
        #expect(await standing(engine).isEmpty)
    }

    @Test("At the first look a notice from before the host started stays while low and goes once there is room")
    func firstLook() async {
        let engine = engine()
        _ = await engine.noteDiskSpace(free: gib, wasLow: nil)
        #expect(await engine.noteDiskSpace(free: gib, wasLow: nil))
        #expect(await standing(engine).count == 1)
        #expect(!(await engine.noteDiskSpace(free: 10 * gib, wasLow: nil)))
        #expect(await standing(engine).isEmpty)
    }
}
