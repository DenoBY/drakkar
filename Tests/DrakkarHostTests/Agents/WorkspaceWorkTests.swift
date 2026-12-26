import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

@Suite("What holds the agents of a host and the reports of their workspaces")
struct WorkspaceWorkTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func turn(_ kinds: [AgentEvent.Kind], session: String = "s1", from start: Double = 0) -> AgentTurn {
        var turn = AgentTurn()
        for (offset, kind) in kinds.enumerated() {
            let event = AgentEvent(
                agent: .impliedAgent,
                paneID: "p",
                sessionID: session,
                receivedAt: now.addingTimeInterval(start + Double(offset)),
                kind: kind
            )
            let at = now.addingTimeInterval(start + Double(offset))
            turn.apply(event, ask: nil, limitResetsAt: nil, now: at)
            turn.followHold(event, now: at)
        }
        return turn
    }

    private var creator: AgentTurn {
        turn([.promptSubmitted(by: .user, title: nil), .turnEnded(lastMessage: "Made ws-1.", work: nil)])
    }

    private var working: AgentTurn {
        turn([.promptSubmitted(by: .user, title: nil)], session: "s2")
    }

    private func child(agents: [String] = ["child"], preparing: Bool = false, setupFailure: String? = nil)
        -> WorkspaceWork.Child
    {
        WorkspaceWork.Child(
            key: "/repo/ws-1",
            folder: "/workspaces/ws-1",
            name: "ws-1",
            requester: AgentRequester(pane: "creator", session: "s1"),
            isPreparing: preparing,
            setupFailure: setupFailure,
            agents: agents
        )
    }

    /// Counts `child` with `turns` at `seconds` past the start and takes its reports.
    private func count(
        _ work: inout WorkspaceWork,
        _ child: WorkspaceWork.Child,
        _ turns: [String: AgentTurn],
        at seconds: Double
    ) -> (WorkspaceWork.Count, failed: Set<String>) {
        let count = WorkspaceWork.count([child], turns: turns)
        let failed = work.takeReports(of: count, turns: turns, now: now.addingTimeInterval(seconds))
        return (count, failed)
    }

    @Test("A child whose agent works holds the agent that created it; its end of turn is its report")
    func holdsAndReports() {
        var work = WorkspaceWork()
        let (busy, _) = count(&work, child(), ["creator": creator, "child": working], at: 2)
        #expect(busy.agents["creator"]?.workspaces == 1)
        #expect(busy.agents["creator"]?.names == ["ws-1"])
        let done = turn(
            [.promptSubmitted(by: .user, title: nil), .turnEnded(lastMessage: "Added it.", work: nil)],
            session: "s2",
            from: 3
        )
        let (free, failed) = count(&work, child(), ["creator": creator, "child": done], at: 5)
        #expect(free.agents["creator"]?.workspaces == 0)
        #expect(failed.isEmpty)
        let keys = work.pending(for: "creator", among: ["creator": creator, "child": done])
        #expect(keys == ["/repo/ws-1"])
        #expect(work.message(keys, now: Date())?.contains("Workspace ws-1 finished") == true)
        #expect(work.message(keys, now: Date())?.contains("Added it.") == true)
    }

    @Test("A report not delivered yet goes by the name the user renamed its child to")
    func reportFollowsRename() {
        var work = WorkspaceWork()
        _ = count(&work, child(), ["creator": creator, "child": working], at: 2)
        let done = turn([.turnEnded(lastMessage: "Added it.", work: nil)], session: "s2", from: 3)
        _ = count(&work, child(), ["creator": creator, "child": done], at: 4)
        var renamed = child()
        renamed.name = "blocks-constructor"
        _ = count(&work, renamed, ["creator": creator, "child": done], at: 5)
        let keys = work.pending(for: "creator", among: ["creator": creator])
        #expect(work.message(keys, now: Date())?.contains("Workspace blocks-constructor finished") == true)
    }

    @Test("A child whose agent exits mid-work ends in error and tells the failure to its creator's release")
    func exitIsAFailure() {
        var work = WorkspaceWork()
        _ = count(&work, child(), ["creator": creator, "child": working], at: 2)
        var exited = working
        exited.noteExit(code: 1, now: now.addingTimeInterval(3))
        let (free, failed) = count(&work, child(), ["creator": creator, "child": exited], at: 4)
        #expect(failed == ["/repo/ws-1"])
        #expect(free.agents["creator"]?.workspaces == 0)
        #expect(work.reports["/repo/ws-1"]?.report.outcome == .error)
    }

    @Test("A setup that fails is its child's report; a child left with no agent was stopped")
    func setupAndStop() {
        var work = WorkspaceWork()
        _ = count(&work, child(agents: [], preparing: true), ["creator": creator], at: 1)
        _ = count(&work, child(agents: [], setupFailure: "npm ERR!"), ["creator": creator], at: 2)
        #expect(work.reports["/repo/ws-1"]?.report.outcome == .setupFailed)
        #expect(work.reports["/repo/ws-1"]?.report.text == "npm ERR!")

        var stopped = WorkspaceWork()
        _ = count(&stopped, child(agents: [], preparing: true), ["creator": creator], at: 1)
        _ = count(&stopped, child(agents: []), ["creator": creator], at: 2)
        #expect(stopped.reports["/repo/ws-1"]?.report.text == WorkspaceWork.stoppedNote)
    }

    @Test("A child whose agent waits for its background work reports the pause once and still holds")
    func pauseReportsOnce() {
        var work = WorkspaceWork()
        _ = count(&work, child(), ["creator": creator, "child": working], at: 2)
        var paused = working
        let steps: [(subagent: String?, kind: AgentEvent.Kind)] = [
            ("a1", .subagentStarted),
            (nil, .turnEnded(lastMessage: "Started the tests.", work: BackgroundWork(agents: ["a1"]))),
        ]
        for (subagent, kind) in steps {
            let event = AgentEvent(
                agent: .impliedAgent,
                paneID: "p",
                sessionID: "s2",
                subagentID: subagent,
                receivedAt: now.addingTimeInterval(4),
                kind: kind
            )
            paused.apply(event, ask: nil, limitResetsAt: nil, now: now.addingTimeInterval(4))
        }
        #expect(paused.status == .waiting(agents: 1))
        let (held, _) = count(&work, child(), ["creator": creator, "child": paused], at: 6)
        #expect(held.agents["creator"]?.workspaces == 1)
        #expect(work.reports["/repo/ws-1"]?.report.outcome == .waiting)
    }

    @Test("Idle mid-work with no end of turn is the user's Esc: the child reports it interrupted")
    func interrupted() {
        var work = WorkspaceWork()
        _ = count(&work, child(), ["creator": creator, "child": working], at: 2)
        var idle = working
        idle.status = .idle
        _ = count(&work, child(), ["creator": creator, "child": idle], at: 3)
        #expect(work.reports["/repo/ws-1"]?.report.outcome == .interrupted)
    }

    @Test("A child at the usage limit wakes its creator only after the user prompts it again")
    func limitWaitsForThePrompt() {
        var work = WorkspaceWork()
        _ = count(&work, child(), ["creator": creator, "child": working], at: 2)
        let limited = turn(
            [.promptSubmitted(by: .user, title: nil), .limitReached(lastMessage: "Out of usage.", work: nil)],
            session: "s2",
            from: 3
        )
        _ = count(&work, child(), ["creator": creator, "child": limited], at: 3)
        let turns = ["creator": creator, "child": limited]
        #expect(work.pending(for: "creator", among: turns, waking: .claude).isEmpty)
        #expect(work.pending(for: "creator", among: turns) == ["/repo/ws-1"])
        var prompted = creator
        prompted.hold.userPromptedAt = now.addingTimeInterval(10)
        #expect(work.pending(for: "creator", among: ["creator": prompted], waking: .claude) == ["/repo/ws-1"])
    }

    @Test("A report goes to the agent on the session its child names, a starting one too, and outlives its child")
    func holderAndGoneChild() {
        var work = WorkspaceWork()
        var relaunched = child()
        relaunched.requester.pane = "old-pane"
        _ = count(&work, relaunched, ["creator": creator, "child": working], at: 2)
        let done = turn([.turnEnded(lastMessage: "Done.", work: nil)], session: "s2", from: 3)
        _ = count(&work, relaunched, ["creator": creator, "child": done], at: 4)
        #expect(work.pending(for: "creator", among: ["creator": creator]) == ["/repo/ws-1"])
        #expect(work.pending(for: "new", among: [:], startingOn: "s1") == ["/repo/ws-1"])
        // The child merged itself and was deleted: its report waits under a key of its own.
        _ = work.takeReports(of: WorkspaceWork.Count(), turns: [:], now: now.addingTimeInterval(5))
        let kept = work.pending(for: "creator", among: ["creator": creator])
        #expect(kept.count == 1 && kept.first?.hasPrefix("gone:") == true)
        work.mark(kept, .delivered)
        _ = work.takeReports(of: WorkspaceWork.Count(), turns: [:], now: now.addingTimeInterval(6))
        #expect(work.reports.isEmpty)
    }

    @Test("A report nobody was there for goes to the conversation that asked once it is resumed, not to its stand-in")
    func reportWaitsForTheConversation() {
        var work = WorkspaceWork()
        var cleared = child()
        cleared.requester.standIn = AgentSeat(pane: "creator", session: "empty")
        let done = turn([.turnEnded(lastMessage: "Done.", work: nil)], session: "s2", from: 3)
        _ = count(&work, cleared, ["child": working], at: 2)
        let (free, _) = count(&work, cleared, ["child": done], at: 4)
        #expect(free.agents.isEmpty)
        let standIn = turn([.promptSubmitted(by: .user, title: nil)], session: "empty")
        #expect(work.pending(for: "creator", among: ["creator": standIn]) == ["/repo/ws-1"])
        #expect(work.pending(for: "resumed", among: ["creator": standIn], startingOn: "s1") == ["/repo/ws-1"])
        #expect(work.pending(for: "creator", among: ["creator": standIn, "resumed": creator]).isEmpty)
    }

    @Test("A busy child one count misses while its folder still holds it keeps its work and reports its end")
    func missedChildStillThere() {
        var work = WorkspaceWork()
        _ = count(&work, child(), ["creator": creator, "child": working], at: 2)
        let done = turn(
            [.promptSubmitted(by: .user, title: nil), .turnEnded(lastMessage: "Done.", work: nil)],
            session: "s2",
            from: 3
        )
        let missing = WorkspaceWork.Count()
        #expect(work.missed(by: missing) == ["/repo/ws-1": "/workspaces/ws-1"])
        _ = work.takeReports(of: missing, turns: [:], now: now.addingTimeInterval(3), stillThere: ["/repo/ws-1"])
        #expect(work.busy["/repo/ws-1"] != nil)
        _ = count(&work, child(), ["creator": creator, "child": done], at: 5)
        #expect(work.pending(for: "creator", among: ["creator": creator]) == ["/repo/ws-1"])
        #expect(work.message(["/repo/ws-1"], now: Date())?.contains("Done.") == true)
    }

    @Test("A busy child a count misses and that is gone from disk is let go of with its work")
    func missedChildGone() {
        var work = WorkspaceWork()
        _ = count(&work, child(), ["creator": creator, "child": working], at: 2)
        _ = work.takeReports(of: WorkspaceWork.Count(), turns: [:], now: now.addingTimeInterval(3))
        #expect(work.busy.isEmpty)
        #expect(work.missed(by: WorkspaceWork.Count()).isEmpty)
    }

    @Test("A child deleted mid-work reports it was deleted, not an error, though Delete made its agent exit")
    func deletedMidWork() {
        var work = WorkspaceWork()
        _ = count(&work, child(), ["creator": creator, "child": working], at: 2)
        var retired = working
        retired.take(.retired, now: now.addingTimeInterval(3))
        retired.noteExit(code: 129, now: now.addingTimeInterval(3))
        let (free, failed) = count(&work, child(), ["creator": creator, "child": retired], at: 4)
        #expect(failed.isEmpty)
        #expect(free.agents["creator"]?.workspaces == 0)
        let keys = work.pending(for: "creator", among: ["creator": creator])
        #expect(
            work.message(keys, now: Date())
                == WorkspaceReport.lead + "\n\nWorkspace ws-1 was deleted before its agent reported."
        )
    }

    @Test("A busy child gone from the count and the disk reports it was deleted, under a key a new one there lacks")
    func deletedChildGone() {
        var work = WorkspaceWork()
        _ = count(&work, child(), ["creator": creator, "child": working], at: 2)
        let missing = WorkspaceWork.Count()
        _ = work.takeReports(of: missing, turns: [:], now: now.addingTimeInterval(3), deleted: ["/repo/ws-1"])
        #expect(work.busy.isEmpty)
        #expect(work.reports["/repo/ws-1"] == nil)
        let keys = work.pending(for: "creator", among: ["creator": creator])
        #expect(keys.count == 1)
        let told = work.message(keys, now: Date())
        #expect(told?.hasSuffix("Workspace ws-1 was deleted before its agent reported.") == true)

        _ = count(&work, child(), ["creator": creator, "child": working], at: 5)
        #expect(work.reports["/repo/ws-1"] == nil)
        #expect(work.pending(for: "creator", among: ["creator": creator]) == keys)
    }

    @Test("A folder holds a workspace while its .git names a gitdir with Drakkar's marker")
    func holdsWorkspaceReadsTheFolder() throws {
        let temp = try TempFolder()
        let folder = try temp.folder("ws-1").path(percentEncoded: false)
        let gitdir = try temp.folder("repo/.git/worktrees/ws-1")
        try temp.write("gitdir: \(gitdir.path(percentEncoded: false))\n", to: "ws-1/.git")
        #expect(!EngineWork.holdsWorkspace(atFolder: folder, log: DrakkarLog.silent))
        let marker = DrakkarWorktreeMarker(
            id: UUID(),
            projectRoot: temp.url.appending(path: "repo").path(percentEncoded: false),
            name: "ws-1",
            branch: "ws-1",
            base: "main",
            createdBy: .agent
        )
        try marker.encoded().write(to: gitdir.appending(path: DrakkarWorktreeMarker.fileName))
        #expect(EngineWork.holdsWorkspace(atFolder: folder, log: DrakkarLog.silent))
        try FileManager.default.removeItem(atPath: folder)
        #expect(!EngineWork.holdsWorkspace(atFolder: folder, log: DrakkarLog.silent))
    }
}
