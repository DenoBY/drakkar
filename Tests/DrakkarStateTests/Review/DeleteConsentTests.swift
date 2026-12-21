import DrakkarModel
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("The ticks of the Delete dialogs and what Delete does with them")
struct DeleteConsentTests {
    private static let mainPath = URL(filePath: "/Users/me/shop/", directoryHint: .isDirectory)

    private static func worktreePath(_ repository: String) -> URL {
        URL(filePath: "/Users/me/.drakkar/worktrees/\(repository)-0011aabb/ws-1/", directoryHint: .isDirectory)
    }

    private static func snapshot(
        repository: String = "shop",
        uncommitted: [String] = [],
        uniqueCommits: Int = 0,
        merged: Bool = true,
        busy: [BusyReason] = []
    ) -> RemovalSnapshot {
        let path = worktreePath(repository)
        let main = ClassifiedWorktree(
            worktree: Worktree(path: mainPath, head: "abc", branch: "main", isDetached: false),
            kind: .main
        )
        let workspace = ClassifiedWorktree(
            worktree: Worktree(path: path, head: "def", branch: "\(repository)/ws-1", isDetached: false),
            kind: .workspace,
            parent: mainPath
        )
        let member = RemovedWorktree(
            path: path,
            kind: .workspace,
            branch: "\(repository)/ws-1",
            lock: nil,
            isMissing: false,
            busy: busy,
            uncommitted: uncommitted,
            uniqueCommits: uniqueCommits,
            mergedIntoBase: merged,
            head: "def"
        )
        return RemovalSnapshot(
            worktrees: [main, workspace],
            target: path,
            members: [member],
            teardown: nil,
            lostWithBranch: merged ? 0 : uniqueCommits
        )
    }

    private static func consent(
        _ snapshot: RemovalSnapshot,
        losesUnlistedWork: Bool = false,
        branchTick: DeleteConsent.BranchTick? = nil
    ) -> DeleteConsent {
        DeleteConsent(
            defaultChoice: RemovalChoice(),
            losesUnlistedWork: losesUnlistedWork,
            branchTick: branchTick,
            outcome: snapshot.outcome
        )
    }

    @Test("A clean worktree needs no tick: Delete is on, and nothing lost is agreed to by hand")
    func cleanNeedsNoTick() {
        let consent = Self.consent(Self.snapshot())
        #expect(!consent.needsWorkTick)
        #expect(consent.summary == nil)
        #expect(consent.blocked == nil)
        #expect(consent.canDelete)
        #expect(consent.choice.deleteBranch == .ifMerged)
        #expect(consent.choice.confirmedBusy)
    }

    @Test("Uncommitted files keep Delete off until the work tick, and only the tick agrees to lose them")
    func workTickAgreesToLostFiles() {
        var consent = Self.consent(Self.snapshot(uncommitted: ["wip.py"]))
        #expect(consent.lostEntries.map(\.uncommittedFiles) == [1])
        #expect(consent.needsWorkTick)
        #expect(!consent.canDelete)
        #expect(!consent.choice.confirmedLosingWork)
        consent.set(.work, to: true)
        #expect(consent.canDelete)
        #expect(consent.choice.confirmedLosingWork)
        consent.set(.work, to: false)
        #expect(!consent.canDelete)
    }

    @Test("Work the removal does not list, such as unsaved files, needs the work tick too")
    func unlistedWorkNeedsTick() {
        var consent = Self.consent(Self.snapshot(), losesUnlistedWork: true)
        #expect(consent.lostEntries.isEmpty)
        #expect(consent.needsWorkTick)
        #expect(!consent.canDelete)
        consent.set(.work, to: true)
        #expect(consent.canDelete)
    }

    @Test("An unmerged branch stays without its tick; the tick alone agrees to lose its commits")
    func branchTickTakesTheBranch() {
        let snapshot = Self.snapshot(uniqueCommits: 2, merged: false)
        let tick = DeleteConsent.BranchTick(scope: .worktree(copyBranches: 0), branch: "shop/ws-1", commits: 2)
        var consent = Self.consent(snapshot, branchTick: tick)
        #expect(!consent.needsWorkTick)
        #expect(consent.canDelete)
        #expect(consent.choice.deleteBranch == .ifMerged)
        consent.set(.branch, to: true)
        #expect(consent.choice.deleteBranch == .force)
        #expect(consent.choice.confirmedLosingWork)
        #expect(consent.canDelete)
        #expect(snapshot.outcome(consent.choice) == .ready)
    }

    @Test("A branch tick the dialog did not offer does not force the branch away")
    func branchTickNotOfferedIsNotTaken() {
        var consent = Self.consent(Self.snapshot())
        consent.set(.branch, to: true)
        #expect(!consent.losesBranch)
        #expect(consent.choice.deleteBranch == .ifMerged)
    }

    @Test("The branch tick does not agree to lose uncommitted files: Delete stays off without the work tick")
    func branchTickIsNotTheWorkTick() {
        let snapshot = Self.snapshot(uncommitted: ["wip.py"], uniqueCommits: 2, merged: false)
        let tick = DeleteConsent.BranchTick(scope: .worktree(copyBranches: 0), branch: "shop/ws-1", commits: 2)
        var consent = Self.consent(snapshot, branchTick: tick)
        consent.set(.branch, to: true)
        #expect(!consent.canDelete)
        #expect(!consent.choice.confirmedLosingWork)
        consent.set(.work, to: true)
        #expect(consent.canDelete)
    }

    @Test("A busy worktree is agreed to by the Delete anyway button, without a tick")
    func busyNeedsNoTick() {
        let consent = Self.consent(Self.snapshot(busy: [.process(pid: 7, name: "node")]))
        #expect(consent.summary?.isBusy == true)
        #expect(!consent.needsWorkTick)
        #expect(consent.canDelete)
    }

    @Test("A removal that cannot be planned keeps Delete off whatever is ticked")
    func blockedStaysOff() {
        var consent = DeleteConsent(
            defaultChoice: RemovalChoice(),
            losesUnlistedWork: false,
            branchTick: nil,
            outcome: { _ in .blocked("The worktree is the main checkout.") }
        )
        consent.set(.work, to: true)
        #expect(consent.blocked == "The worktree is the main checkout.")
        #expect(!consent.canDelete)
    }

    private static func removal(_ repository: String, _ snapshot: RemovalSnapshot) throws -> ProjectRemoval {
        ProjectRemoval(
            projectRoot: URL(filePath: "/Users/me/shop/\(repository)/", directoryHint: .isDirectory),
            base: "main",
            removed: try #require(snapshot.members.first),
            children: [],
            teardown: nil,
            agent: nil,
            agentBusy: false,
            snapshot: snapshot
        )
    }

    private static func groupFacts(_ members: [ProjectRemoval]) -> GroupDeleteFacts {
        let folder = URL(filePath: "/Users/me/shop/.worktrees/shop-1a2b/ws-1/", directoryHint: .isDirectory)
        return GroupDeleteFacts(
            workspace: WorkspaceModel(path: folder, isMain: false, branch: "ws-1", folderName: "ws-1"),
            group: WorkspaceGroup(
                id: UUID(),
                name: "ws-1",
                branch: "ws-1",
                root: URL(filePath: "/Users/me/shop/", directoryHint: .isDirectory),
                folder: folder,
                members: []
            ),
            members: members,
            root: nil,
            keptFiles: [],
            defaultChoice: RemovalChoice()
        )
    }

    @Test("A workspace of several repositories offers one branch tick for every unmerged project, named by the first")
    func groupBranchTick() throws {
        let api = try Self.removal("api", Self.snapshot(repository: "api"))
        let web = try Self.removal("web", Self.snapshot(repository: "web", uniqueCommits: 2, merged: false))
        let docs = try Self.removal("docs", Self.snapshot(repository: "docs", uniqueCommits: 1, merged: false))
        var consent = DeleteConsent(Self.groupFacts([api, web, docs]))
        #expect(
            consent.branchTick == DeleteConsent.BranchTick(scope: .everyProject, branch: "web/ws-1", commits: 3)
        )
        #expect(consent.canDelete)
        consent.set(.branch, to: true)
        #expect(consent.choice.deleteBranch == .force)
        #expect(consent.canDelete)
        #expect(DeleteConsent(Self.groupFacts([api])).branchTick == nil)
    }

    @Test("Uncommitted files of any project keep Delete of the whole workspace off until the work tick")
    func groupWorkTick() throws {
        let api = try Self.removal("api", Self.snapshot(repository: "api"))
        let web = try Self.removal("web", Self.snapshot(repository: "web", uncommitted: ["wip.ts"]))
        var consent = DeleteConsent(Self.groupFacts([api, web]))
        #expect(consent.lostEntries.map(\.worktree) == [Self.worktreePath("web")])
        #expect(!consent.canDelete)
        consent.set(.work, to: true)
        #expect(consent.canDelete)
    }
}
