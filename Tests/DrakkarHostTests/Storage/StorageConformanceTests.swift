import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import Foundation
import Synchronization
import Testing

/// `backlog.*`, `review.notebook.notes.*` and `preferences.*`: what every host keeps the same, changed by several clients at
/// once.
extension HostSuites.HostConformanceTests {
    /// A client of `host` named `id`, connected.
    private func client(
        _ id: String,
        of host: any HostUnderTest,
        configuration: HostClient.Configuration = .linuxTests
    ) async throws -> HostClient {
        let client = HostClient(
            identity: HostClient.Identity(
                build: host.identity.build,
                client: ClientInfo(kind: .mac, id: id, name: id),
                requiresExactBuild: true
            ),
            configuration: configuration
        )
        try await client.connect(over: try await host.connect())
        return client
    }

    private static let project = "/projects/sundial"
    private static let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    @Test(arguments: HostKind.allCases)
    func twoClientsChangeDifferentTasksAndBothChangesStay(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let first = HostBacklogStorage(client: try await client("first", of: host), delay: .zero)
            let second = HostBacklogStorage(client: try await client("second", of: host), delay: .zero)
            var start = Backlog()
            try start.add(title: "One", at: Self.now)
            try start.add(title: "Two", at: Self.now)
            first.keep(start, project: Self.project, previous: Backlog())
            await first.flush()

            let mine = try #require(await first.load(project: Self.project))
            let theirs = try #require(await second.load(project: Self.project))
            var edited = mine
            try edited.edit(1, title: "One, edited", body: "")
            var labelled = theirs
            try labelled.setLabel(.bug, of: 2)
            first.keep(edited, project: Self.project, previous: mine)
            second.keep(labelled, project: Self.project, previous: theirs)
            async let one: Void = first.flush()
            async let two: Void = second.flush()
            _ = await (one, two)

            let kept = try #require(await first.load(project: Self.project))
            #expect(kept.task(1)?.title == "One, edited")
            #expect(kept.task(2)?.label == .bug)
        }
    }

    @Test(arguments: HostKind.allCases)
    func tasksTwoClientsAddUnderOneNumberAreBothKept(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let first = HostBacklogStorage(client: try await client("first", of: host), delay: .zero)
            let second = HostBacklogStorage(client: try await client("second", of: host), delay: .zero)
            var mine = Backlog()
            try mine.add(title: "Mine", at: Self.now)
            var theirs = Backlog()
            try theirs.add(title: "Theirs", at: Self.now)
            first.keep(mine, project: Self.project, previous: Backlog())
            await first.flush()
            second.keep(theirs, project: Self.project, previous: Backlog())
            await second.flush()

            let kept = try #require(await second.load(project: Self.project))
            #expect(kept.tasks.map(\.title) == ["Theirs", "Mine"])
            #expect(Set(kept.tasks.map(\.number)) == [1, 2])
            #expect(kept.nextNumber == 3)
        }
    }

    @Test(arguments: HostKind.allCases)
    func aChangeOfATaskTheHostNumberedAnewReachesThatTask(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let first = HostBacklogStorage(client: try await client("first", of: host), delay: .zero)
            let second = HostBacklogStorage(client: try await client("second", of: host), delay: .zero)
            var theirs = Backlog()
            try theirs.add(title: "Theirs", at: Self.now)
            first.keep(theirs, project: Self.project, previous: Backlog())
            await first.flush()

            // The second adds its task under the number the first took, then edits it before it reads the backlog.
            var mine = Backlog()
            try mine.add(title: "Mine", at: Self.now)
            second.keep(mine, project: Self.project, previous: Backlog())
            await second.flush()
            var edited = mine
            try edited.edit(1, title: "Mine, edited", body: "")
            try edited.setLabel(.bug, of: 1)
            second.keep(edited, project: Self.project, previous: mine)
            await second.flush()

            let kept = try #require(await second.load(project: Self.project))
            #expect(kept.task(1)?.title == "Theirs")
            #expect(kept.task(1)?.label == nil)
            #expect(kept.task(2)?.title == "Mine, edited")
            #expect(kept.task(2)?.label == .bug)

            // Once it read the host's numbers, its changes go out under them.
            var next = kept
            try next.edit(1, title: "Theirs, edited", body: "")
            second.keep(next, project: Self.project, previous: kept)
            await second.flush()
            let after = try #require(await first.load(project: Self.project))
            #expect(after.tasks.map(\.title).sorted() == ["Mine, edited", "Theirs, edited"])
            #expect(after.task(2)?.title == "Mine, edited")
        }
    }

    @Test(arguments: HostKind.allCases)
    func aChangeMadeOfflineOfATaskTheHostThenNumbersAnewReachesThatTask(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let first = HostBacklogStorage(client: try await client("first", of: host), delay: .zero)
            let connection = try await client("second", of: host)
            let second = HostBacklogStorage(client: connection, delay: .zero)
            await connection.disconnect()

            // Offline, the second adds its task and edits it: both wait under its own number.
            var mine = Backlog()
            try mine.add(title: "Mine", at: Self.now)
            second.keep(mine, project: Self.project, previous: Backlog())
            await second.flush()
            var edited = mine
            try edited.edit(1, title: "Mine, edited", body: "")
            second.keep(edited, project: Self.project, previous: mine)
            await second.flush()
            // Meanwhile the first takes that number.
            var theirs = Backlog()
            try theirs.add(title: "Theirs", at: Self.now.addingTimeInterval(1))
            first.keep(theirs, project: Self.project, previous: Backlog())
            await first.flush()

            try await connection.connect(over: try await host.connect())
            let kept = try #require(await second.load(project: Self.project))
            #expect(kept.task(1)?.title == "Theirs")
            #expect(kept.task(2)?.title == "Mine, edited")
            let after = try #require(await first.load(project: Self.project))
            #expect(after.task(1)?.title == "Theirs")
            #expect(after.task(2)?.title == "Mine, edited")
        }
    }

    @Test func aTaskAddedAgainUnderItsNumberIsNotAddedTwice() throws {
        var backlog = Backlog()
        try backlog.add(title: "Mine", at: Self.now)
        let added = BacklogChanges(from: Backlog(), to: backlog)
        // The host's copy carries the date to the millisecond.
        let read = try JSONDecoder().decode(
            Backlog.self,
            from: try JSONEncoder().encode(added.applied(to: Backlog()).backlog)
        )
        #expect(added.applied(to: read).backlog.tasks.map(\.title) == ["Mine"])
        #expect(added.applied(to: read).renumbered.isEmpty)
        var other = Backlog()
        try other.add(title: "Theirs", at: Self.now.addingTimeInterval(1))
        #expect(added.applied(to: other).backlog.tasks.map(\.title).sorted() == ["Mine", "Theirs"])
    }

    @Test(arguments: HostKind.allCases)
    func twoClientsChangeNotesOfOneCopyAndBothChangesStay(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let first = HostReviewNotesStore(client: try await client("first", of: host), delay: .zero)
            let second = HostReviewNotesStore(client: try await client("second", of: host), delay: .zero)
            let copy = "/projects/sundial/.worktrees/ws-1"
            let mine = LineNote(note: ReviewNote(path: "a.py", line: 1, code: "x", text: "Mine"), onRemovedLine: false)
            let theirs = LineNote(
                note: ReviewNote(path: "a.py", line: 1, code: "x", text: "Theirs"),
                onRemovedLine: false
            )
            let draft = NoteDraft(place: NoteDraft.Place(line: 3, onRemovedLine: false), text: "Half")
            async let one: Void = {
                first.keep([copy: CopyReviewNotes(notes: [mine])], project: Self.project, previous: [:])
                await first.flush()
            }()
            async let two: Void = {
                second.keep(
                    [copy: CopyReviewNotes(notes: [theirs], drafts: ["b.py": draft])],
                    project: Self.project,
                    previous: [:]
                )
                await second.flush()
            }()
            _ = await (one, two)

            let kept = try #require(await first.load(project: Self.project)?[copy])
            #expect(Set(kept.notes.map(\.note.text)) == ["Mine", "Theirs"])
            #expect(kept.drafts == ["b.py": draft])
        }
    }

    @Test(arguments: HostKind.allCases)
    func twoClientsChangeDifferentSettingsAndBothStay(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let first = HostProjectPreferences(client: try await client("first", of: host), delay: .zero)
            let second = HostProjectPreferences(client: try await client("second", of: host), delay: .zero)
            let root = URL(filePath: "/projects/sundial/", directoryHint: .isDirectory)
            let empty = ProjectPreferences(root: root)
            var branch = empty
            branch.lastBranchType = "fix"
            var favourites = empty
            favourites.favouritesOnly = true
            favourites.favouriteSessions = ["s1"]
            first.keep(branch, previous: empty)
            second.keep(favourites, previous: empty)
            async let one: Void = first.flush()
            async let two: Void = second.flush()
            _ = await (one, two)

            let kept = try #require(await first.load())
            #expect(kept.count == 1)
            #expect(kept.first?.lastBranchType == "fix")
            #expect(kept.first?.favouriteSessions == ["s1"])
            #expect(kept.first?.favouritesOnly == true)

            var cleared = try #require(kept.first)
            cleared.lastBranchType = nil
            cleared.favouritesOnly = false
            cleared.favouriteSessions = []
            first.keep(cleared, previous: try #require(kept.first))
            await first.flush()
            #expect(await second.load()?.isEmpty == true)
        }
    }

    @Test(arguments: HostKind.allCases)
    func aClientHearsOfAnotherClientsChangesNotOfItsOwn(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let first = HostBacklogStorage(client: try await client("first", of: host), delay: .zero)
            let second = HostBacklogStorage(client: try await client("second", of: host), delay: .zero)
            var heard = second.changes().makeAsyncIterator()
            var own = first.changes().makeAsyncIterator()
            // Each subscription starts with "anything may have changed".
            #expect(await heard.next() == .some(nil))
            #expect(await own.next() == .some(nil))
            var backlog = Backlog()
            try backlog.add(title: "One", at: Self.now)
            first.keep(backlog, project: Self.project, previous: Backlog())
            await first.flush()
            #expect(await heard.next() == .some(Self.project))

            var more = backlog
            try more.add(title: "Two", at: Self.now)
            second.keep(more, project: Self.project, previous: backlog)
            await second.flush()
            // The first hears only the second's change: its own did not come back to it.
            #expect(await own.next() == .some(Self.project))
            #expect(await first.load(project: Self.project)?.tasks.count == 2)
        }
    }

    @Test(arguments: HostKind.allCases)
    func twoClientsOfOneInstallationHearOfEachOthersChanges(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            // The app and a background program of one Mac name the same installation.
            let app = HostBacklogStorage(client: try await client("this-mac", of: host), delay: .zero)
            let background = HostBacklogStorage(client: try await client("this-mac", of: host), delay: .zero)
            var heard = app.changes().makeAsyncIterator()
            #expect(await heard.next() == .some(nil))
            var backlog = Backlog()
            try backlog.add(title: "One", at: Self.now)
            background.keep(backlog, project: Self.project, previous: Backlog())
            await background.flush()
            #expect(await heard.next() == .some(Self.project))
        }
    }

    @Test(arguments: HostKind.allCases)
    func aChangeThatDidNotReachTheHostGoesOnceItCan(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let connection = try await client("first", of: host)
            let failures = Failures()
            let notes = HostReviewNotesStore(client: connection, delay: .zero, failed: failures.record)
            await connection.disconnect()
            let copy = "/projects/sundial/.worktrees/ws-1"
            let note = LineNote(note: ReviewNote(path: "a.py", line: 1, code: "x", text: "Mine"), onRemovedLine: false)
            notes.keep([copy: CopyReviewNotes(notes: [note])], project: Self.project, previous: [:])
            await notes.flush()
            // Offline, nothing can be read: the caller keeps what it shows.
            #expect(await notes.load(project: Self.project) == nil)

            try await connection.connect(over: try await host.connect())
            #expect(await notes.load(project: Self.project)?[copy]?.notes == [note])
            let other = HostReviewNotesStore(client: try await client("second", of: host), delay: .zero)
            #expect(await other.load(project: Self.project)?[copy]?.notes == [note])
            #expect(failures.methods.allSatisfy { $0 != "review.notebook.notes.change" })
        }
    }

    @Test(arguments: HostKind.allCases)
    func aChangeTheHostMayHaveForgottenIsDroppedAndReadAgain(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            var configuration = HostClient.Configuration.linuxTests
            configuration.changeRetryLimit = .zero
            let connection = try await client("first", of: host, configuration: configuration)
            let failures = Failures()
            let notes = HostReviewNotesStore(client: connection, delay: .zero, failed: failures.record)
            var heard = notes.changes().makeAsyncIterator()
            #expect(await heard.next() == .some(nil))
            await connection.disconnect()
            let copy = "/projects/sundial/.worktrees/ws-1"
            let note = LineNote(note: ReviewNote(path: "a.py", line: 1, code: "x", text: "Mine"), onRemovedLine: false)
            notes.keep([copy: CopyReviewNotes(notes: [note])], project: Self.project, previous: [:])
            await notes.flush()

            try await connection.connect(over: try await host.connect())
            #expect(await notes.load(project: Self.project) == [:])
            #expect(failures.methods.contains("review.notebook.notes.change"))
            var key: String??
            repeat { key = await heard.next() } while key == .some(nil)
            #expect(key == .some(Self.project))
        }
    }
}

/// The calls a store said failed.
private final class Failures: Sendable {
    private let recorded = Mutex<[String]>([])

    var methods: [String] { recorded.withLock { $0 } }

    var record: CallFailure {
        { method, _ in self.recorded.withLock { $0.append(method) } }
    }
}
