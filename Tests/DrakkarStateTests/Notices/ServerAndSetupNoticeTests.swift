import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// The servers' news in their own category, and a workspace's failed setup told as a finish.
@MainActor
@Suite("Server and setup notices")
struct ServerAndSetupNoticeTests {
    @Test("A machine's news goes by the server switches, not Drakkar's; Away keeps its own category")
    func machineNewsIsTheServers() async throws {
        let harness = Harness()
        _ = await harness.open()
        let center = harness.store.noticeCenter
        harness.store.appNotices.post(.linkLost(machine: "dev-1", reconnecting: true))
        harness.store.appNotices.post(.updateFailed(machine: "dev-2", reason: "The server has no home folder."))
        harness.store.appNotices.post(.signInExpired(.claude, machine: "dev-3", workspaces: []))
        let shown = center.stacks.values.joined()
        #expect(shown.count == 3)
        #expect(shown.allSatisfy { $0.category == .server })
        let away = AwaySummary(since: "23:40", events: 2, waiting: 0, machines: ["dev-1"])
        harness.store.appNotices.tellAway(away)
        #expect(center.firstNotice { $0 == .machine(.away(away)) }?.category == .finished)
    }

    @Test("Back online takes the notice of the lost link off the stack, without a missed mark")
    func backOnlineReplacesLost() async throws {
        let harness = Harness()
        _ = await harness.open()
        let center = harness.store.noticeCenter
        harness.store.appNotices.post(.linkLost(machine: "dev-1", reconnecting: true))
        harness.store.appNotices.post(.backOnline(machine: "dev-1"))
        #expect(center.stacks.values.joined().map(\.content) == [.machine(.backOnline(machine: "dev-1"))])
        #expect(center.history.map(\.content) == [.machine(.linkLost(machine: "dev-1", reconnecting: true))])
        #expect(center.missedCount == 0)
    }

    @Test("Switched off, the server category keeps its news out of the window and quiet")
    func serverSwitchesOff() async throws {
        let harness = Harness()
        _ = await harness.open()
        harness.store.appSettings.settings.notifications.setShown(false, for: .server)
        harness.store.appNotices.post(.linkLost(machine: "dev-1", reconnecting: true))
        #expect(harness.store.noticeCenter.stacks.values.joined().isEmpty)
        #expect(harness.store.noticeCenter.history.count == 1)
    }

    @Test("A failed setup is a finish: the workspace, its command, the exit and the last line printed")
    func setupFailedNotice() async throws {
        let harness = Harness()
        let project = await harness.open()
        project.updatePreferences { $0.setupCommand = "npm ci\nnpm run build" }
        let printed = Data("added 12 packages\nnpm ERR! ERESOLVE could not resolve\n\n".utf8)
        harness.worktrees.createSetup.withLock { $0 = .finished(ProcessResult(status: 1, stderr: printed)) }
        await project.creations.newWorkspace(agent: .claude)
        let workspace = try #require(project.workspaces.first)
        let notice = try #require(
            harness.store.noticeCenter.firstNotice { content in
                if case .setupFailed = content { true } else { false }
            }
        )
        guard case .setupFailed(let failed) = notice.content else { return }
        #expect(notice.category == .finished)
        #expect(failed.title == "Setup failed in \(workspace.name)")
        #expect(failed.command == "npm ci")
        #expect(failed.outcome == "exited with 1")
        #expect(failed.error == "npm ERR! ERESOLVE could not resolve")
        #expect(PathKey.normalized(failed.path) == PathKey.normalized(workspace.path))
        #expect(harness.store.canAct(on: notice.content))

        // Retry is over once the setup passes: the strip it acts on went.
        harness.worktrees.setupResult.withLock { $0 = .finished(ProcessResult(status: 0)) }
        await project.setups.runFailedSetupAgain(in: workspace.path)
        #expect(project.setups.status(at: workspace.path) == nil)
        #expect(!harness.store.canAct(on: notice.content))
    }

    @Test("A setup the user stopped tells nothing: they stopped it")
    func stoppedSetupTellsNothing() async throws {
        let harness = Harness()
        let project = await harness.open()
        harness.worktrees.setupRunsUntilStopped.withLock { $0 = ("npm run dev", "") }
        let creation = Task { await project.creations.newWorkspace(agent: .claude) }
        #expect(await eventually { project.creations.pending.first?.setupCommand == "npm run dev" })
        project.creations.stopSetup(of: try #require(project.creations.pending.first?.id))
        await creation.value
        let told = harness.store.noticeCenter.firstNotice { content in
            if case .setupFailed = content { true } else { false }
        }
        #expect(told == nil)
    }
}
