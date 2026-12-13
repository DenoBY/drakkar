import DrakkarModel
import Foundation
import Testing

@Suite("Backlog and shared settings replicated between machines")
struct ReplicationTests {
    private static let created = Date(timeIntervalSinceReferenceDate: 800_000_000)

    /// Brings `to` everything `from` holds, as a client does with `changes` and `apply`.
    private static func send(_ from: BacklogReplica, to: inout BacklogReplica, now: Int64) {
        to.apply(from.changes(since: to.position), now: now)
    }

    /// A replica of id `id` that wrote `backlog` as its own change.
    private static func replica(_ id: String, holding backlog: Backlog, now: Int64) -> BacklogReplica {
        var replica = BacklogReplica(id: id)
        _ = replica.change(BacklogChanges(from: Backlog(), to: backlog), now: now)
        return replica
    }

    /// Two replicas holding one backlog of `titles`, the first made by `a`, as after a first sync.
    private static func pair(_ titles: [String]) throws -> (BacklogReplica, BacklogReplica) {
        var backlog = Backlog()
        for title in titles.reversed() { try backlog.add(title: title, at: created) }
        let a = Self.replica("a", holding: backlog, now: 1_000)
        var b = BacklogReplica(id: "b")
        send(a, to: &b, now: 1_000)
        return (a, b)
    }

    private static func change(_ replica: inout BacklogReplica, now: Int64, _ body: (inout Backlog) throws -> Void)
        rethrows
    {
        let before = replica.backlog
        var after = before
        try body(&after)
        _ = replica.change(BacklogChanges(from: before, to: after), now: now)
    }

    @Test("A clock that goes back still stamps every write after the ones it made and saw")
    func clockGoesBack() {
        var clock = HybridClock(node: "b")
        let first = clock.tick(now: 5_000)
        let behind = clock.tick(now: 1_000)
        #expect(behind > first)
        clock.observe(HybridTime(millis: 9_000, counter: 4, node: "a"))
        let after = clock.tick(now: 2_000)
        #expect(after > HybridTime(millis: 9_000, counter: 4, node: "a"))
        #expect(after.node == "b")
    }

    @Test("Two machines change different fields of one task: both changes stay on both")
    func differentFieldsBothStay() throws {
        var (a, b) = try Self.pair(["One"])
        try Self.change(&a, now: 2_000) { try $0.edit(1, title: "One, edited", body: "") }
        try Self.change(&b, now: 2_001) { try $0.setLabel(.bug, of: 1) }
        Self.send(a, to: &b, now: 3_000)
        Self.send(b, to: &a, now: 3_000)
        #expect(a.backlog == b.backlog)
        #expect(a.backlog.task(1)?.title == "One, edited")
        #expect(a.backlog.task(1)?.label == .bug)
    }

    @Test("Two machines change one field: the later time wins on both, whichever way the changes go")
    func sameFieldLaterWins() throws {
        var (a, b) = try Self.pair(["One"])
        try Self.change(&b, now: 2_500) { try $0.edit(1, title: "From b", body: "") }
        try Self.change(&a, now: 2_000) { try $0.edit(1, title: "From a", body: "") }
        Self.send(a, to: &b, now: 3_000)
        Self.send(b, to: &a, now: 3_000)
        #expect(a.backlog.task(1)?.title == "From b")
        #expect(b.backlog.task(1)?.title == "From b")
    }

    @Test("A machine whose clock went back still wins with a change made after it saw the other's")
    func clockBehindKeepsOrder() throws {
        var (a, b) = try Self.pair(["One"])
        try Self.change(&a, now: 90_000) { try $0.edit(1, title: "From a, clock ahead", body: "") }
        Self.send(a, to: &b, now: 1_000)
        try Self.change(&b, now: 1_000) { try $0.edit(1, title: "From b, after it", body: "") }
        Self.send(b, to: &a, now: 90_001)
        #expect(a.backlog.task(1)?.title == "From b, after it")
        #expect(b.backlog.task(1)?.title == "From b, after it")
    }

    @Test("Changes applied again change nothing")
    func applyIsIdempotent() throws {
        var (a, b) = try Self.pair(["One", "Two"])
        try Self.change(&a, now: 2_000) { try $0.move(2, to: .done, listed: { _ in false }, at: Self.created) }
        let changes = a.changes(since: b.position)
        let applied = b.apply(changes, now: 3_000)
        #expect(applied)
        let once = b
        let again = b.apply(changes, now: 4_000)
        #expect(!again)
        #expect(b == once)
        #expect(b.changes(since: a.position).writes.isEmpty)
    }

    @Test("A machine away while two others change catches up through the hub, theirs and its own")
    func offlineCatchesUpThroughHub() throws {
        var hub = BacklogReplica(id: "mac")
        var backlog = Backlog()
        try backlog.add(title: "One", at: Self.created)
        var a = Self.replica("a", holding: backlog, now: 1_000)
        var b = BacklogReplica(id: "b")
        Self.send(a, to: &hub, now: 1_000)
        Self.send(hub, to: &b, now: 1_000)

        // b is away: a changes, the hub takes it; b changes too.
        try Self.change(&a, now: 2_000) { try $0.edit(1, title: "Edited on a", body: "") }
        try Self.change(&b, now: 2_100) { try $0.add(title: "Added on b", at: Self.created) }
        Self.send(a, to: &hub, now: 2_200)
        Self.send(hub, to: &a, now: 2_200)

        // b comes back: the hub takes its changes, then gives it everything else.
        Self.send(b, to: &hub, now: 3_000)
        Self.send(hub, to: &b, now: 3_000)
        Self.send(hub, to: &a, now: 3_000)
        #expect(a.backlog == hub.backlog)
        #expect(b.backlog == hub.backlog)
        #expect(hub.backlog.tasks.map(\.title) == ["Added on b", "Edited on a"])
    }

    @Test("Tasks two machines added apart under one number keep both, numbered the same everywhere")
    func sameNumberApart() throws {
        var (a, b) = try Self.pair(["One"])
        try Self.change(&a, now: 2_000) { try $0.add(title: "On a", at: Self.created) }
        try Self.change(&b, now: 2_001) { try $0.add(title: "On b", at: Self.created) }
        Self.send(a, to: &b, now: 3_000)
        Self.send(b, to: &a, now: 3_000)
        Self.send(a, to: &b, now: 3_000)
        #expect(a.backlog == b.backlog)
        #expect(Set(a.backlog.tasks.map(\.number)) == [1, 2, 3])
        #expect(a.backlog.tasks.first { $0.title == "On a" }?.number == 2)
        #expect(a.backlog.tasks.first { $0.title == "On b" }?.number == 3)
        #expect(a.backlog.nextNumber == 4)
    }

    @Test("A client's change by a number another machine's task took since goes to the task the client meant")
    func staleNumberGoesToItsTask() throws {
        var (a, b) = try Self.pair(["One"])
        try Self.change(&a, now: 2_000) { try $0.add(title: "On a", at: Self.created.addingTimeInterval(1)) }
        try Self.change(&b, now: 2_001) { try $0.add(title: "On b", at: Self.created.addingTimeInterval(2)) }
        // A client of b read the backlog with its task as #2, then the machines came together.
        let read = b.backlog
        Self.send(a, to: &b, now: 3_000)
        Self.send(b, to: &a, now: 3_000)
        #expect(b.backlog.tasks.first { $0.title == "On b" }?.number == 3)

        var edited = read
        try edited.edit(2, title: "On b, edited", body: "")
        _ = b.change(BacklogChanges(from: read, to: edited), now: 4_000)
        #expect(b.backlog.task(3)?.title == "On b, edited")
        #expect(b.backlog.task(2)?.title == "On a")

        var removed = read
        _ = try removed.delete(2, listed: { _ in false })
        _ = b.change(BacklogChanges(from: read, to: removed), now: 5_000)
        #expect(b.backlog.task(3) == nil)
        #expect(b.backlog.task(2)?.title == "On a")
    }

    @Test("A machine's lower next number does not take back the one another kept")
    func nextNumberNeverGoesBack() throws {
        var backlog = Backlog()
        for title in ["One", "Two", "Three"] { try backlog.add(title: title, at: Self.created) }
        _ = try backlog.delete(3, listed: { _ in false })
        _ = try backlog.delete(2, listed: { _ in false })
        var a = Self.replica("a", holding: backlog, now: 1_000)
        var b = BacklogReplica(id: "b")
        try Self.change(&b, now: 2_000) { try $0.add(title: "On b", at: Self.created) }
        Self.send(b, to: &a, now: 3_000)
        Self.send(a, to: &b, now: 3_000)
        #expect(a.backlog == b.backlog)
        // #2 and #3 were given on a and deleted: the task that clashed with #1 takes #4, not one of theirs.
        #expect(a.backlog.task(1)?.title == "One")
        #expect(a.backlog.task(4)?.title == "On b")
        try Self.change(&b, now: 4_000) { try $0.add(title: "Next", at: Self.created) }
        #expect(b.backlog.task(5)?.title == "Next")
    }

    @Test("A task one machine removed stays removed when another edited it meanwhile")
    func removalWins() throws {
        var (a, b) = try Self.pair(["One", "Two"])
        try Self.change(&a, now: 2_000) { _ = try $0.delete(1, listed: { _ in false }) }
        try Self.change(&b, now: 2_500) { try $0.edit(1, title: "Edited late", body: "") }
        Self.send(a, to: &b, now: 3_000)
        Self.send(b, to: &a, now: 3_000)
        #expect(a.backlog.tasks.map(\.number) == [2])
        #expect(b.backlog == a.backlog)
        // The number of a removed task is never given again.
        try Self.change(&b, now: 4_000) { try $0.add(title: "New", at: Self.created) }
        #expect(b.backlog.task(3)?.title == "New")
    }

    @Test("A removed task's title, body, label and projects are emptied: neither replica keeps its text")
    func removalEmptiesText() throws {
        var (a, b) = try Self.pair(["One", "Two"])
        try Self.change(&a, now: 2_000) { try $0.edit(1, title: "Secret plan", body: "with details") }
        Self.send(a, to: &b, now: 2_000)
        try Self.change(&a, now: 3_000) { _ = try $0.delete(1, listed: { _ in false }) }
        Self.send(a, to: &b, now: 3_000)
        for replica in [a, b] {
            let text = String(bytes: try JSONEncoder().encode(replica), encoding: .utf8) ?? ""
            #expect(!text.contains("Secret plan"))
            #expect(!text.contains("with details"))
            #expect(replica.backlog.tasks.map(\.number) == [2])
        }
    }

    @Test("A backlog kept before replicas reads the same as a replica, numbers, order and fields")
    func heldBacklogReadsTheSame() throws {
        var backlog = Backlog()
        try backlog.add(title: "One", body: "Body", label: .feature, projects: ["api"], at: Self.created)
        try backlog.add(title: "Two", at: Self.created)
        try backlog.add(title: "Three", at: Self.created)
        try backlog.move(2, to: .done, listed: { _ in false }, at: Self.created.addingTimeInterval(60))
        _ = try backlog.delete(3, listed: { _ in false })
        let replica = BacklogReplica(id: "a", holding: backlog, now: 1_000)
        #expect(replica.backlog == backlog)
        #expect(replica.backlog.nextNumber == 4)
    }

    @Test("A task added between two keeps its place on the machine that gets it")
    func orderBetween() throws {
        var (a, b) = try Self.pair(["One", "Two", "Three"])
        let removed = try #require(a.backlog.task(2))
        try Self.change(&a, now: 2_000) { _ = try $0.delete(2, listed: { _ in false }) }
        Self.change(&a, now: 2_100) { $0.restore(removed, at: 1) }
        Self.send(a, to: &b, now: 3_000)
        #expect(b.backlog.tasks.map(\.title) == ["One", "Two", "Three"])
    }

    @Test("Two machines star different branches: both stars stay; a machine's own settings stay its own")
    func preferencesMerge() throws {
        let root = URL(filePath: "/projects/sundial", directoryHint: .isDirectory)
        var onA = ProjectPreferences(root: root)
        onA.favouriteBranches = ["refs/heads/main"]
        onA.setupCommand = "make setup"
        onA.favouritesOnly = true
        var onB = ProjectPreferences(root: URL(filePath: "/srv/sundial", directoryHint: .isDirectory))
        onB.favouriteBranches = ["refs/heads/dev"]
        var a = PreferencesReplica(id: "a")
        var b = PreferencesReplica(id: "b")
        a.seed(onA, now: 1_000)
        b.seed(onB, now: 1_001)
        b.apply(a.changes(since: b.position))
        a.apply(b.changes(since: a.position))

        let change = try #require(b.change(of: onB))
        let entries = try change.applied(to: [onB])
        let merged = try #require(entries.first)
        #expect(merged.favouriteBranches == ["refs/heads/dev", "refs/heads/main"])
        #expect(merged.favouritesOnly)
        #expect(merged.setupCommand == nil)
        #expect(merged.root == onB.root)
        #expect(a.change(of: onA)?.values["favouriteBranches"] == .array(["refs/heads/dev", "refs/heads/main"]))
    }

    @Test("The shared lines of the copy list reach every machine; each machine's own list stays its own")
    func sharedCopyList() throws {
        var onA = ProjectPreferences(root: URL(filePath: "/a"), copyPaths: [".env", "vendor/"])
        onA.sharedCopyList = SharedCopyList(sync: [".claude/skills"])
        let onB = ProjectPreferences(root: URL(filePath: "/b"), copyPaths: [".env.server"])
        var a = PreferencesReplica(id: "a")
        var b = PreferencesReplica(id: "b")
        // A write of the own list, as one from before the shared lines, is not shared any more.
        _ = a.record(onA, keys: ["copyPaths", "sharedCopyList"], now: 1_000)
        b.apply(a.changes(since: b.position))
        let change = try #require(b.change(of: onB))
        #expect(Set(change.values.keys) == ["sharedCopyList"])
        let merged = try #require(try change.applied(to: [onB]).first)
        #expect(merged.sharedCopyList == onA.sharedCopyList)
        #expect(merged.copyPaths == [".env.server"])
        #expect(SharedPreferences.keys["copyPaths"] == nil && SharedPreferences.keys["sharedFilesBaselines"] == nil)
    }

    @Test("A machine's entry from before replicas undoes nothing another machine wrote")
    func seedDoesNotUndo() {
        var onA = ProjectPreferences(root: URL(filePath: "/a"))
        onA.hideSharedDatabaseWarning = true
        onA.favouriteSessions = ["s1"]
        var a = PreferencesReplica(id: "a")
        var b = PreferencesReplica(id: "b")
        a.seed(onA, now: 1_000)
        b.apply(a.changes(since: b.position))
        let wrote = b.seed(ProjectPreferences(root: URL(filePath: "/b")), now: 5_000)
        #expect(!wrote)
        let change = b.change(of: ProjectPreferences(root: URL(filePath: "/b")))
        #expect(change?.values["hideSharedDatabaseWarning"] == true)
        #expect(change?.values["favouriteSessions"] == .array(["s1"]))
    }

    @Test("A change that takes a star off on one machine takes it off on the other")
    func recordedRemoval() {
        var entry = ProjectPreferences(root: URL(filePath: "/a"))
        entry.favouriteSessions = ["s1", "s2"]
        entry.setupCommand = "make"
        var a = PreferencesReplica(id: "a")
        var b = PreferencesReplica(id: "b")
        a.seed(entry, now: 1_000)
        b.apply(a.changes(since: b.position))
        entry.favouriteSessions = ["s2"]
        entry.setupCommand = nil
        let wrote = a.record(entry, keys: ["favouriteSessions", "setupCommand"], now: 2_000)
        #expect(wrote)
        b.apply(a.changes(since: b.position))
        var onB = ProjectPreferences(root: URL(filePath: "/b"))
        onB.favouriteSessions = ["s1", "s2"]
        onB.setupCommand = "make on b"
        #expect(b.change(of: onB)?.values == ["favouriteSessions": .array(["s2"])])
    }
}
