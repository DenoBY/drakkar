import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// The outcomes Review and projects keep in their slots, read as results and shown by the notice center, on
/// real repositories.
@Suite("Notice slots", .serialized, .hangGuard)
@MainActor
struct NoticeSlotTests {
    /// The token of the fake hook server: what this Drakkar's agents carry.
    private static let token = "t"

    /// Waits until the sends the slots of `project` and its Review scheduled have reached the center.
    private func settle(_ project: ProjectStore, _ review: ReviewStore) async {
        await review.noticeRelay.sending?.value
        await project.noticeRelay.sending?.value
        await project.carryRelay.sending?.value
    }

    /// Every Review notice the center took, in the stacks and the history.
    private func reviewNotices(_ app: AppStore) -> [ReviewNotice] {
        (Array(app.noticeCenter.stacks.values.joined()) + app.noticeCenter.history).compactMap { notice in
            if case .review(let review) = notice.content { review } else { nil }
        }
    }

    @Test("Review's outcome stays in its slot once the project's window shows it: nothing clears it")
    func slotKeepsOutcome() async throws {
        let disk = try await DiskWorkspaces()
        let project = await disk.open(disk.repo())
        let window = try #require(disk.app.appWindows.window(of: project))
        let review = disk.center.store(for: project)
        let failure = ReviewNotice.failure(title: "Merge failed", detail: "conflict")
        review.notice = failure
        #expect(await eventually { reviewNotices(disk.app) == [failure] })
        #expect(disk.app.noticeCenter.stack(in: .project(window.id)).map(\.content) == [.review(failure)])
        #expect(review.notice == failure)
    }

    @Test("Held work that puts the slot's earlier outcome back shows nothing: neither its own nor the earlier again")
    func heldRewriteShowsNothing() async throws {
        let disk = try await DiskWorkspaces()
        let project = await disk.open(disk.repo())
        let review = disk.center.store(for: project)
        let earlier = ReviewNotice.done(title: "Pushed", detail: "main")
        review.notice = earlier
        #expect(await eventually { reviewNotices(disk.app) == [earlier] })

        // As a merged child's removal runs the Delete of its workspace and tells it in a notice of its own.
        let told = await review.holdingNotices {
            let shown = review.notice
            review.notice = .deleted(title: "ws-1 deleted", detail: "", teardownFailed: false, output: nil, undo: nil)
            try? await Task.sleep(for: .milliseconds(50))
            let told = review.notice
            review.notice = shown
            return told
        }
        await settle(project, review)
        #expect(told != earlier)
        #expect(reviewNotices(disk.app) == [earlier])
        #expect(review.notice == earlier)
    }

    @Test("A merge with Delete shows one notice: the merged one, with the Delete's Undo")
    func mergeWithDeleteShowsOne() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let project = await disk.open(repo)
        let workspace = try await disk.newWorkspace(in: project, type: "feature", name: "merged")
        try disk.write("merged.txt", "m\n", in: workspace.path)
        try await disk.commitAll("merged", in: workspace.path)
        let review = disk.center.store(for: project)
        await review.finish.beginMerge(workspace)
        await review.finish.runMerge(.mergeCommit, deleteAfter: true)
        #expect(!disk.exists(workspace.path))
        await settle(project, review)
        let shown = reviewNotices(disk.app)
        #expect(shown.count == 1, "\(shown)")
        guard case .merged(let name, _, _, _, true, _, let undo?, _, _, _)? = shown.first else {
            Issue.record("expected the merged notice with Undo, got \(shown)")
            return
        }
        #expect(name == "merged")
        #expect(undo.name == "merged")
    }

    @Test("An older failure in the slot is not the reason of an agent's Delete that stopped without one")
    func olderFailureIsNoReason() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        await disk.app.start(launchDirectory: nil)
        _ = await disk.app.hookListening.launcher?.value
        let project = await disk.open(repo)
        let workspace = try await disk.newWorkspace(in: project)
        let main = try #require(project.tabState.addTab(in: repo, kind: .shell, start: nil).orderedPanes.first)
        let review = disk.center.store(for: project)
        let pids = try await disk.startLeftBehind(in: workspace.path, ["ugrep"], token: Self.token)
        // Once what was left running is stopped: an older failure lands in the slot, and the workspace goes
        // from the list, so the removal stops without a notice of its own.
        disk.leftBehind.afterStop.withLock { hook in
            hook = { @MainActor in
                review.notice = .failure(title: "Merge failed", detail: "An older reason.")
                project.workspaces.removeAll { $0 === workspace }
            }
        }
        let result = await AgentWorkspaceBroker(app: disk.app).call(
            tool: DrakkarMCPTools.deleteWorkspace,
            arguments: ["workspace": .string(project.toolName(of: workspace))],
            agentID: main.agentID
        )
        #expect(result.isError)
        #expect(
            result.text
                == "Not deleted: It changed while the Delete started. Try again. What agents left running there was "
                + "stopped first: ugrep (pid \(pids[0]))."
        )
        // The older failure was shown before the Delete cleared the slot.
        let older = ReviewNotice.failure(title: "Merge failed", detail: "An older reason.")
        #expect(await eventually { reviewNotices(disk.app).contains(older) })
    }

    @Test("Teardowns that failed in an earlier run are an unsolved problem after the launch")
    func earlierTeardownFailures() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        var project = await disk.open(repo)
        #expect(project.settings.saveWorkspaceSettings(setup: nil, teardown: "exit 1", copy: []))
        let workspace = try await disk.newWorkspace(in: project)
        let review = disk.center.store(for: project)
        await review.finish.beginDelete(workspace)
        await review.finish.runDelete(choice: try review.deleteDialog().defaultChoice)
        await disk.app.workspaceTrash.trash.purgeWaiting()
        let failed = try #require(disk.app.workspaceTrash.failedTeardowns(of: repo).first)

        await disk.relaunch()
        project = try #require(disk.app.appWindows.project(at: repo))
        #expect(
            await eventually {
                disk.app.noticeCenter.problems.contains { problem in
                    guard case .teardownFailed(let entry) = problem else { return false }
                    return entry.recordFile == failed.recordFile
                }
            }
        )
        #expect(
            disk.app.workspaceTrash.failedTeardowns(of: project.project.root).map(\.recordFile) == [failed.recordFile]
        )
    }
}
