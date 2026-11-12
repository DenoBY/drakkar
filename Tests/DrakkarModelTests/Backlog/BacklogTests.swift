import DrakkarModel
import Foundation
import Testing

struct BacklogTests {
    private static let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private static let workspace = BacklogWorkspace(path: "/p/.worktrees/ws-1", branch: "fix/git-log-keeps")
    private static let parent = BacklogWorkspace(path: "/p/.worktrees/ws-2", branch: "feature/parent")
    private static func listed(_: String) -> Bool { true }
    private static func unlisted(_: String) -> Bool { false }

    /// A backlog with one task in progress in ``workspace``.
    private static func started() throws -> Backlog {
        var backlog = Backlog()
        try backlog.add(title: "Git log keeps the old branch", label: .bug, at: now)
        try backlog.take(1, link: .workspace(workspace), listed: listed)
        return backlog
    }

    @Test("New tasks go to the top of Todo with numbers never given twice")
    func add() throws {
        var backlog = Backlog()
        try backlog.add(title: "  First  ", at: Self.now)
        try backlog.add(title: "Second", body: "**why**", label: .idea, projects: ["web"], at: Self.now)
        #expect(backlog.tasks.map(\.number) == [2, 1])
        #expect(backlog.tasks.map(\.title) == ["Second", "First"])
        #expect(backlog.tasks.allSatisfy { $0.status == .todo })
        _ = try backlog.delete(2, listed: Self.listed)
        try backlog.add(title: "Third", at: Self.now)
        #expect(backlog.task(3)?.title == "Third")
        #expect(backlog.nextNumber == 4)
    }

    @Test("A task needs a title, when added and when edited")
    func emptyTitle() throws {
        var backlog = Backlog()
        #expect(throws: BacklogError.emptyTitle) {
            var copy = backlog
            try copy.add(title: " \n", at: Self.now)
        }
        try backlog.add(title: "Task", at: Self.now)
        #expect(throws: BacklogError.emptyTitle) {
            var copy = backlog
            try copy.edit(1, title: "", body: "x")
        }
        try backlog.edit(1, title: "Renamed", body: "Body")
        #expect(backlog.task(1)?.title == "Renamed")
        #expect(backlog.task(1)?.body == "Body")
        #expect(throws: BacklogError.noTask(9)) {
            var copy = backlog
            try copy.edit(9, title: "x", body: "")
        }
    }

    @Test("In progress is reached only through an agent, never by hand")
    func notByHand() throws {
        var backlog = Backlog()
        try backlog.add(title: "Task", at: Self.now)
        #expect(throws: BacklogError.notByHand) {
            var copy = backlog
            try copy.move(1, to: .inProgress, listed: Self.listed, at: Self.now)
        }
        try backlog.take(1, link: .mainSession(paneID: UUID(), sessionID: "s"), listed: Self.listed)
        #expect(backlog.task(1)?.status == .inProgress)
    }

    @Test("A workspace the project lists holds its task: no Move to, Status or Delete; the label still changes")
    func heldByWorkspace() throws {
        var backlog = try Self.started()
        let held = BacklogError.heldByWorkspace(Self.workspace)
        #expect(throws: held) {
            var copy = backlog
            try copy.move(1, to: .todo, listed: Self.listed, at: Self.now)
        }
        #expect(throws: held) {
            var copy = backlog
            try copy.move(1, to: .done, listed: Self.listed, at: Self.now)
        }
        #expect(throws: held) {
            var copy = backlog
            try copy.delete(1, listed: Self.listed)
        }
        #expect(throws: held) {
            var copy = backlog
            try copy.finish(1, commit: "abc", listed: Self.listed, at: Self.now)
        }
        #expect(throws: held) {
            var copy = backlog
            try copy.take(1, link: .workspace(Self.parent), listed: Self.listed)
        }
        try backlog.setLabel(.feature, of: 1)
        #expect(backlog.task(1)?.label == .feature)
        #expect(backlog.task(1)?.isHeld(listed: Self.listed) == true)
    }

    @Test("A workspace gone from the list holds nothing, or the task could never be freed")
    func unlistedWorkspace() throws {
        var backlog = try Self.started()
        #expect(backlog.task(1)?.isHeld(listed: Self.unlisted) == false)
        try backlog.move(1, to: .todo, listed: Self.unlisted, at: Self.now)
        #expect(backlog.task(1)?.status == .todo)
        #expect(backlog.task(1)?.link == nil)
    }

    @Test("A task in main is free: Todo drops the session, Done keeps it")
    func taskInMain() throws {
        var backlog = Backlog()
        try backlog.add(title: "A", at: Self.now)
        try backlog.add(title: "B", at: Self.now)
        let session = BacklogLink.mainSession(paneID: UUID(), sessionID: "s")
        try backlog.take(1, link: session, listed: Self.listed)
        try backlog.take(2, link: session, listed: Self.listed)
        try backlog.move(1, to: .todo, listed: Self.listed, at: Self.now)
        #expect(backlog.task(1)?.link == nil)
        try backlog.finish(2, commit: "abc123", listed: Self.listed, at: Self.now)
        #expect(backlog.task(2)?.status == .done)
        #expect(backlog.task(2)?.commit == "abc123")
        #expect(backlog.task(2)?.doneAt == Self.now)
        #expect(backlog.task(2)?.link == session)
    }

    @Test("Done by hand from Todo; back to Todo clears Done")
    func doneByHand() throws {
        var backlog = Backlog()
        try backlog.add(title: "A", at: Self.now)
        try backlog.move(1, to: .done, listed: Self.listed, at: Self.now)
        #expect(backlog.task(1)?.status == .done)
        #expect(backlog.task(1)?.doneAt == Self.now)
        try backlog.move(1, to: .todo, listed: Self.listed, at: Self.now)
        #expect(backlog.task(1)?.status == .todo)
        #expect(backlog.task(1)?.doneAt == nil)
    }

    @Test("Merge into main makes the task done with the merge commit; the undone merge brings it back")
    func merged() throws {
        var backlog = try Self.started()
        let mergedChanged = backlog.apply(.merged(workspace: Self.workspace.path, commit: "m1", at: Self.now))
        #expect(mergedChanged)
        #expect(backlog.task(1)?.status == .done)
        #expect(backlog.task(1)?.commit == "m1")
        #expect(backlog.task(1)?.isHeld(listed: Self.listed) == false)
        // A later Delete of the merged workspace leaves a done task alone.
        let deletedChanged = backlog.apply(.deleted(workspace: Self.workspace.path, batch: UUID()))
        #expect(!deletedChanged)
        let undoneChanged = backlog.apply(.mergeUndone(workspace: Self.workspace.path))
        #expect(undoneChanged)
        #expect(backlog.task(1)?.status == .inProgress)
        #expect(backlog.task(1)?.commit == nil)
    }

    @Test("Merge into a parent workspace moves the link to the parent, the task stays in progress")
    func mergedIntoParent() throws {
        var backlog = try Self.started()
        backlog.apply(.mergedIntoParent(workspace: Self.workspace.path, parent: Self.parent))
        #expect(backlog.task(1)?.status == .inProgress)
        #expect(backlog.task(1)?.link == .workspace(Self.parent))
    }

    @Test("A workspace moved to another machine takes its tasks along: their link is its folder there")
    func movedToAnotherMachine() throws {
        var backlog = try Self.started()
        let there = BacklogWorkspace(path: "/home/dev/projects/drakkar/.worktrees/feature", branch: "feature")
        let changed = backlog.apply(.moved(workspace: Self.workspace.path, to: there))
        #expect(changed)
        #expect(backlog.task(1)?.status == .inProgress)
        #expect(backlog.task(1)?.link == .workspace(there))
        let again = backlog.apply(.moved(workspace: Self.workspace.path, to: there))
        #expect(!again)
    }

    @Test("Delete sends the task back to Todo; its Undo puts it in progress in the same workspace")
    func deleteAndUndo() throws {
        var backlog = try Self.started()
        let batch = UUID()
        backlog.apply(.deleted(workspace: Self.workspace.path, batch: batch))
        #expect(backlog.task(1)?.status == .todo)
        #expect(backlog.task(1)?.link == nil)
        #expect(backlog.task(1)?.deletion == BacklogDeletion(batch: batch, workspace: Self.workspace))
        let otherBatchChanged = backlog.apply(.deletionUndone(batch: UUID()))
        #expect(!otherBatchChanged)
        backlog.apply(.deletionUndone(batch: batch))
        #expect(backlog.task(1)?.status == .inProgress)
        #expect(backlog.task(1)?.link == .workspace(Self.workspace))
        #expect(backlog.task(1)?.deletion == nil)
    }

    @Test("A purge or a new start forgets the Delete; a Forget has none")
    func forgetDeletion() throws {
        var backlog = try Self.started()
        let batch = UUID()
        backlog.apply(.deleted(workspace: Self.workspace.path, batch: batch))
        backlog.apply(.batchPurged(batch))
        #expect(backlog.task(1)?.deletion == nil)
        let purgedUndoChanged = backlog.apply(.deletionUndone(batch: batch))
        #expect(!purgedUndoChanged)

        backlog = try Self.started()
        backlog.apply(.deleted(workspace: Self.workspace.path, batch: batch))
        try backlog.take(1, link: .workspace(Self.parent), listed: Self.listed)
        #expect(backlog.task(1)?.deletion == nil)

        backlog = try Self.started()
        backlog.apply(.deleted(workspace: Self.workspace.path, batch: nil))
        #expect(backlog.task(1)?.status == .todo)
        #expect(backlog.task(1)?.deletion == nil)
    }

    @Test("Events of another workspace change nothing")
    func otherWorkspace() throws {
        var backlog = try Self.started()
        let other = "/p/.worktrees/ws-9"
        let mergedChanged = backlog.apply(.merged(workspace: other, commit: nil, at: Self.now))
        #expect(!mergedChanged)
        let deletedChanged = backlog.apply(.deleted(workspace: other, batch: UUID()))
        #expect(!deletedChanged)
        let addedChanged = backlog.apply(.projectAdded(name: "web", workspace: other))
        #expect(!addedChanged)
    }

    @Test("A workspace made for a task puts it in progress there and forgets an earlier Delete")
    func taken() throws {
        var backlog = try Self.started()
        backlog.apply(.deleted(workspace: Self.workspace.path, batch: UUID()))
        backlog.apply(.taken(task: 1, link: .workspace(Self.parent)))
        #expect(backlog.task(1)?.status == .inProgress)
        #expect(backlog.task(1)?.link == .workspace(Self.parent))
        #expect(backlog.task(1)?.deletion == nil)
        let otherChanged = backlog.apply(.taken(task: 9, link: .workspace(Self.workspace)))
        #expect(!otherChanged)
    }

    @Test("A workspace made for a task another listed workspace holds by then leaves the task there")
    func takenKeepsHeldTask() throws {
        var backlog = try Self.started()
        let heldChanged = backlog.apply(.taken(task: 1, link: .workspace(Self.parent)), listed: Self.listed)
        #expect(!heldChanged)
        #expect(backlog.task(1)?.link == .workspace(Self.workspace))
        let againChanged = backlog.apply(.taken(task: 1, link: .workspace(Self.workspace)), listed: Self.listed)
        #expect(!againChanged)
        backlog.apply(.taken(task: 1, link: .workspace(Self.parent)), listed: Self.unlisted)
        #expect(backlog.task(1)?.link == .workspace(Self.parent))
    }

    @Test("A task in main follows its agent onto a new session, by the pane or, after a relaunch, by the session")
    func sessionMoved() throws {
        var backlog = try Self.started()
        let pane = UUID()
        let restored = UUID()
        backlog.apply(.taken(task: 1, link: .mainSession(paneID: pane, sessionID: "a")))
        backlog.apply(.sessionMoved(pane: pane, from: "a", to: "b"))
        #expect(backlog.task(1)?.link == .mainSession(paneID: pane, sessionID: "b"))
        let sharedChanged = backlog.apply(.sessionMoved(pane: restored, from: nil, to: "c"))
        #expect(!sharedChanged)
        backlog.apply(.sessionMoved(pane: restored, from: "b", to: "c"))
        #expect(backlog.task(1)?.link == .mainSession(paneID: restored, sessionID: "c"))
        let otherChanged = backlog.apply(.sessionMoved(pane: UUID(), from: "z", to: "d"))
        #expect(!otherChanged)
    }

    @Test("A project added to the task's workspace joins its projects once")
    func projectAdded() throws {
        var backlog = try Self.started()
        backlog.apply(.projectAdded(name: "web", workspace: Self.workspace.path))
        backlog.apply(.projectAdded(name: "web", workspace: Self.workspace.path))
        #expect(backlog.task(1)?.projects == ["web"])
    }

    @Test("Delete and its Undo put the task back where it was, with its number")
    func restore() throws {
        var backlog = Backlog()
        try backlog.add(title: "A", at: Self.now)
        try backlog.add(title: "B", at: Self.now)
        try backlog.add(title: "C", at: Self.now)
        let removed = try backlog.delete(2, listed: Self.listed)
        #expect(backlog.tasks.map(\.number) == [3, 1])
        backlog.restore(removed.task, at: removed.index)
        #expect(backlog.tasks.map(\.number) == [3, 2, 1])
        #expect(backlog.nextNumber == 4)
    }

    @Test("The next number is past every task's, whatever was saved")
    func nextNumber() {
        let task = BacklogTask(number: 7, title: "T", createdAt: Self.now)
        #expect(Backlog(tasks: [task], nextNumber: 2).nextNumber == 8)
        #expect(Backlog().isUnused)
    }

    @Test("A task reads back as written; a label or link it cannot read costs only itself")
    func coding() throws {
        var backlog = try Self.started()
        backlog.apply(.deleted(workspace: Self.workspace.path, batch: UUID()))
        let task = try #require(backlog.task(1))
        let data = try JSONEncoder().encode(task)
        #expect(try JSONDecoder().decode(BacklogTask.self, from: data) == task)
        let json = #"{"number": 3, "title": "T", "status": "todo", "createdAt": 0, "label": "docs", "link": {"x": 1}}"#
        let read = try JSONDecoder().decode(BacklogTask.self, from: Data(json.utf8))
        #expect(read.label == nil)
        #expect(read.link == nil)
        #expect(read.body.isEmpty)
        #expect(read.projects.isEmpty)
    }
}
