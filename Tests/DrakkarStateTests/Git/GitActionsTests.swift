import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Git actions of a project window", .hangGuard)
struct GitActionsTests {
    private static let outgoing = Commit(
        hash: "a1b2c3d4",
        parents: [],
        author: "me",
        email: "me@example.com",
        date: Date(timeIntervalSince1970: 0),
        subject: "Add notes"
    )

    @Test("Each running action and an open dialog make the project busy")
    func busy() {
        let actions = GitActions()
        #expect(!actions.isBusy)
        let flags: [ReferenceWritableKeyPath<GitActions, Bool>] = [
            \.isCheckingOut, \.isUpdatingAll, \.isUpdating, \.isPushing, \.isIntegrating,
        ]
        for flag in flags {
            actions[keyPath: flag] = true
            #expect(actions.isBusy)
            actions[keyPath: flag] = false
        }
        let dialogs = OpenDialogs()
        actions.dialogs = dialogs
        #expect(actions.isBusy)
        dialogs.isPresenting = false
        #expect(!actions.isBusy)
    }

    @Test("A push shows in the corner once its window closes, and another push waits for it")
    func pushOneAtATime() async throws {
        let harness = Harness(repository: FakeRepository(commits: [Self.outgoing]))
        let project = await harness.open()
        let actions = GitActions()
        let store = PushStore(project: project, details: FakeDetails())
        await store.load()
        #expect(store.canPush)
        harness.git.pushes.close()

        let first = Task { await actions.push(store) }
        #expect(await eventually { actions.isPushing })
        let activity = try #require(harness.store.activities.activities.first)
        #expect(activity.title == "Pushing main")
        #expect(activity.isShownElsewhere)
        let other = PushStore(project: project, details: FakeDetails())
        await other.load()
        #expect(await actions.push(other) == nil)
        actions.pushWindowClosed(other)
        #expect(harness.store.activities.activities.first?.isShownElsewhere == true)
        actions.pushWindowClosed(store)
        #expect(harness.store.activities.activities.first?.isShownElsewhere == false)

        harness.git.pushes.open()
        let end = try #require(await first.value)
        guard case .pushed(let report) = end else {
            Issue.record("Pushed: \(end)")
            return
        }
        #expect(report.title == "Pushed main to origin/main")
        #expect(!actions.isPushing)
        #expect(harness.store.activities.activities.isEmpty)
    }

    @Test("A push that cannot run does not start")
    func pushRefused() async {
        let harness = Harness()
        let project = await harness.open()
        let actions = GitActions()
        let store = PushStore(project: project, details: FakeDetails())
        await store.load()
        #expect(!store.canPush)
        #expect(await actions.push(store) == nil)
        #expect(!actions.isPushing)
        #expect(harness.store.activities.activities.isEmpty)
    }

    @Test("⌥⌘T on a branch that cannot update asks in the window, with nothing running after")
    func updateAsks() async {
        let harness = Harness()
        let project = await harness.open()
        let actions = GitActions()
        let update = UpdateStore(project: project, details: FakeDetails())
        #expect(await actions.start(update) == .asks)
        #expect(!actions.isUpdating)
        #expect(harness.store.activities.activities.isEmpty)
        #expect(actions.run(update) { _ in } == nil)
    }

    @Test("Merge of a branch's menu holds other git work from the call on, and tells once git is done")
    func integrateOneAtATime() async throws {
        let harness = Harness()
        let project = await harness.open()
        let actions = GitActions()
        var told: [BranchIntegration.Outcome] = []
        let tell: (BranchIntegration.Outcome) async -> Void = { told.append($0) }

        let merge = try #require(actions.integrate(.merge, "topic", in: project, details: FakeDetails(), then: tell))
        #expect(actions.isIntegrating)
        #expect(harness.store.activities.activities.map(\.title) == ["Merging topic into main"])
        #expect(actions.integrate(.rebase, "topic", in: project, details: FakeDetails(), then: tell) == nil)
        #expect(actions.cherryPick("a1b2c3d4", in: project, details: FakeDetails(), then: tell) == nil)

        await merge.value
        #expect(!actions.isIntegrating)
        #expect(harness.store.activities.activities.isEmpty)
        let upToDate = GitActionReport(title: "main is up to date", detail: "It already has everything of topic")
        #expect(told == [.done(upToDate)])
    }

    @Test("Merge, Rebase and Cherry-pick do not start while a merge or rebase waits in the main checkout")
    func integrateRefusedOnStop() async {
        let stop = GitOperation(
            kind: .merge,
            branch: "main",
            incoming: "origin/main",
            incomingCommit: "abc",
            unmergedPaths: ["a.py"],
            conflictedPaths: ["a.py"]
        )
        let harness = Harness(repository: FakeRepository(operation: stop))
        let project = await harness.open()
        let actions = GitActions()
        #expect(actions.integrate(.merge, "topic", in: project, details: FakeDetails()) { _ in } == nil)
        #expect(actions.cherryPick("a1b2c3d4", in: project, details: FakeDetails()) { _ in } == nil)
        #expect(!actions.isIntegrating)
    }

    @Test("A Checkout from a branch's menu does not start while other git work runs")
    func checkoutWhileBusy() async throws {
        let harness = Harness(repository: FakeRepository(branches: ["main", "topic"]))
        let project = await harness.open()
        let actions = GitActions()
        actions.isUpdatingAll = true
        let topic = BranchRef(name: "topic", fullName: "refs/heads/topic", kind: .local, target: "abc")
        #expect(try await actions.checkOut(topic, in: project, details: FakeDetails()) == nil)
        #expect(!actions.isCheckingOut)
    }

    @Test("Commit and Push opens Push for the main checkout and a branch with an upstream, forced after an amend")
    func pushAfterCommit() {
        #expect(PushAfterCommit(isMain: true, upstream: nil, amendsPushedCommit: false) == .push(force: false))
        #expect(PushAfterCommit(isMain: false, upstream: "origin/ws", amendsPushedCommit: true) == .push(force: true))
        #expect(
            PushAfterCommit(isMain: false, upstream: nil, amendsPushedCommit: false) == .firstPushOfWorkspace
        )
    }

    @Test("Push… of a folder of several opens the projects ahead of their upstream, in order")
    func pushQueue() async {
        let harness = Harness()
        let opened = await harness.open()
        let projects = ["api", "docs", "web"].map { name in
            ProjectStore(project: Project(root: URL(filePath: "/tmp/\(name)")), services: opened.services, app: nil)
        }
        projects[0].gitState.ahead = 2
        projects[2].gitState.ahead = 1
        var queue = PushQueue(projects)
        #expect(!queue.isEmpty)
        #expect(queue.next() === projects[0])
        #expect(queue.next() === projects[2])
        #expect(queue.next() == nil)
        #expect(queue.isEmpty)
        #expect(PushQueue([projects[1]]).isEmpty)
    }
}

/// Git dialogs the test opens and closes by hand.
private final class OpenDialogs: GitDialogs {
    var isPresenting = true
}
