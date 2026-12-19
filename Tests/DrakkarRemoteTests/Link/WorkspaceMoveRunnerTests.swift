import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarMachineLink
@testable import DrakkarRemote
@testable import DrakkarState

/// What a move cut off or cancelled does by the target's journal: goes on, waits, or gives the tabs back; and a move
/// whose project closed.
@MainActor
@Suite(.hangGuard)
struct WorkspaceMoveRunnerTests {
    let id = UUID()

    private func status(_ step: MoveStatus.Step) -> MoveStatus {
        MoveStatus(id: id, role: .target, step: step, workspace: URL(filePath: "/home/me/projects/app/ws-1"))
    }

    /// A target that answers each `move.status` with `status`, or refuses it without one.
    private func target(answering status: MoveStatus?? = .none) async throws -> HostClient {
        let host = ScriptedHost()
        if let status { try await host.answer("move.status", with: status) }
        let client = Self.client()
        let (clientEnd, hostEnd) = InMemoryTransport.pair()
        await host.accept(hostEnd)
        try await client.connect(over: clientEnd)
        return client
    }

    private static func client() -> HostClient {
        HostClient(
            identity: HostClient.Identity(
                build: "100",
                client: ClientInfo(kind: .mac, id: "mac-1", name: "This Mac"),
                requiresExactBuild: true
            )
        )
    }

    @Test func theTargetTookTheWorkspaceOnlyFromItsCommitOn() async throws {
        for (step, took) in [(MoveStatus.Step.verified, false), (.committed, true), (.released, true)] {
            let target = try await target(answering: status(step))
            #expect(await WorkspaceMoveRunner.targetTook(id, on: target) == took)
        }
        let forgot = try await target(answering: .some(nil))
        #expect(await WorkspaceMoveRunner.targetTook(id, on: forgot) == false)
    }

    @Test func aTargetThatDoesNotTellLeavesItUnknown() async throws {
        #expect(await WorkspaceMoveRunner.targetTook(id, on: Self.client()) == nil)
        let refusing = try await target()
        #expect(await WorkspaceMoveRunner.targetTook(id, on: refusing) == nil)
    }

    @Test func theTabsComeBackOnlyWhereTheWorkspaceSurelyStayed() {
        #expect(WorkspaceMoveRunner.givesBackTabs(targetTook: false, switching: true))
        #expect(!WorkspaceMoveRunner.givesBackTabs(targetTook: true, switching: false))
        #expect(WorkspaceMoveRunner.givesBackTabs(targetTook: nil, switching: false))
        #expect(!WorkspaceMoveRunner.givesBackTabs(targetTook: nil, switching: true))
    }

    private static func route(to target: HostClient = client()) -> WorkspaceMoveRunner.Route {
        let root = URL(filePath: "/Users/me/Projects/app")
        return WorkspaceMoveRunner.Route(
            tab: nil,
            source: nil,
            workspace: WorkspaceModel(
                path: root.appending(path: "ws-1"),
                isMain: false,
                branch: "fix",
                folderName: "ws-1"
            ),
            project: Project(root: root),
            sourceClient: Self.client(),
            from: "This Mac",
            to: "dev-1",
            target: HostID(rawValue: "server-1"),
            targetClient: target,
            targetIsServer: true,
            sourceIsServer: false
        )
    }

    @Test func aMoveWhoseProjectClosedEndsAtItsNextStepAndLeavesItsJournalsToTheCleanup() async {
        var ended = false
        let runner = WorkspaceMoveRunner(route: Self.route(), places: nil) { ended = true }
        runner.retry()
        #expect(await eventually { ended && !runner.holdsMove })
    }

    /// A move cancelled as it runs, whose target holds Cancel's `sessions.abort` until `taken` opens.
    private func cancelled(taken: Latch) async throws -> (WorkspaceMoveRunner, ScriptedHost) {
        let host = ScriptedHost()
        await host.hold("sessions.abort", until: taken)
        let target = Self.client()
        let (clientEnd, hostEnd) = InMemoryTransport.pair()
        await host.accept(hostEnd)
        try await target.connect(over: clientEnd)
        let runner = WorkspaceMoveRunner(route: Self.route(to: target), places: nil) {}
        runner.retry()
        runner.cancel()
        return (runner, host)
    }

    @Test func theCleanupLeavesAMoveAloneWhileCancelTakesItBack() async throws {
        let taken = Latch()
        let (runner, host) = try await cancelled(taken: taken)
        #expect(await eventually { await host.params(of: "sessions.abort").count == 1 })
        #expect(runner.holdsMove)
        taken.open()
        #expect(await eventually { !runner.holdsMove })
    }

    @Test func cancelAskedAgainTakesTheMoveBackOnce() async throws {
        let taken = Latch()
        let (runner, host) = try await cancelled(taken: taken)
        runner.cancel()
        #expect(await eventually { await host.params(of: "sessions.abort").count >= 1 })
        taken.open()
        #expect(await eventually { !runner.holdsMove })
        #expect(await host.params(of: "sessions.abort").count == 1)
        #expect(await host.params(of: "move.abort").count == 1)
    }
}
