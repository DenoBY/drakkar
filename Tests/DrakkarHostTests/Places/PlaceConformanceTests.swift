import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import Foundation
import Synchronization
import Testing

/// `places.*`: what every host does the same with the main checkouts of projects on its machine.
extension HostSuites.HostConformanceTests {
    /// A repository on `side` with a commit on main, a branch only it has, an origin, a file not committed and a
    /// worktree.
    private static func makeRepository(on side: MoveSide) async throws -> URL {
        let parent = try await side.disk.makeFolder(named: "places")
        let repository = parent.appending(path: "sundial", directoryHint: .isDirectory)
        try await side.disk.write("one\n", to: repository.appending(path: "README.md"))
        try await side.git(["init", "-q", "-b", "main"], in: repository)
        try await side.git(["add", "README.md"], in: repository)
        try await side.git(["commit", "-q", "-m", "first"], in: repository)
        try await side.git(["remote", "add", "origin", "https://example.com/dev/sundial.git"], in: repository)
        // origin/main has main's commit: only `spike` is the place's alone.
        try await side.git(["update-ref", "refs/remotes/origin/main", "HEAD"], in: repository)
        try await side.git(["branch", "spike"], in: repository)
        try await side.disk.write("two\n", to: repository.appending(path: "spike.txt"))
        try await side.git(["checkout", "-q", "spike"], in: repository)
        try await side.git(["add", "spike.txt"], in: repository)
        try await side.git(["commit", "-q", "-m", "spike"], in: repository)
        try await side.git(["checkout", "-q", "main"], in: repository)
        try await side.disk.write("draft\n", to: repository.appending(path: "draft.txt"))
        return repository
    }

    @Test(arguments: HostKind.allCases)
    func aPlaceComesFromAFolderAndGoesAsideUntilLetGo(kind: HostKind) async throws {
        try await Self.withMoveSide(kind) { side in
            let places = HostPlaces(client: side.client)
            let repository = try await Self.makeRepository(on: side)
            let worktree = repository.deletingLastPathComponent().appending(path: "ws-1", directoryHint: .isDirectory)
            try await side.git(
                ["worktree", "add", "-q", "-b", "ws-1", worktree.path(percentEncoded: false)],
                in: repository
            )

            let facts = try await places.info(repository.path)
            #expect(facts.exists)
            #expect(facts.project == nil)
            let held = try #require(facts.repository)
            #expect(held.origin == "https://example.com/dev/sundial.git")
            #expect(held.branch == "main")
            #expect(held.roots.count == 1)
            #expect(held.head?.count == 40)
            #expect(held.uncommitted == 1)
            // ws-1 starts at main's commit, which origin has.
            #expect(held.branchesOnlyHere == ["spike"])
            #expect(held.worktrees == 1)
            #expect(try await places.info((repository.appending(path: "none")).path).exists == false)
            #expect(try await places.info((repository.deletingLastPathComponent()).path).repository == nil)

            let project = ProjectID()
            let place = try await places.open(project, at: repository.path)
            #expect(place.project == project)
            #expect(try await places.list() == [place])
            #expect(try await places.info(repository.path).project == project)
            // Again is the same place; another project cannot have it, nor can the project have two.
            #expect(try await places.open(project, at: repository.path) == place)
            await #expect(throws: HostError.place(.placeOfAnother(project))) {
                try await places.open(ProjectID(), at: repository.path)
            }
            await #expect(throws: HostError.place(.notARepository)) {
                try await places.open(ProjectID(), at: repository.appending(path: "none").path)
            }

            // A place workspaces are made from stays.
            await #expect(throws: HostError.place(.hasWorktrees(1))) { try await places.remove(repository.path) }
            try await side.git(["worktree", "remove", "--force", worktree.path(percentEncoded: false)], in: repository)
            let removal = try await places.remove(repository.path)
            #expect(removal.place == place)
            #expect(try await !side.disk.exists(repository))
            #expect(try await places.list().isEmpty)
            await #expect(throws: HostError.place(.notAPlace)) { try await places.remove(repository.path) }

            #expect(try await places.restore(removal.id) == place)
            #expect(try await side.disk.exists(repository.appending(path: "draft.txt")))
            #expect(try await places.list() == [place])
            await #expect(throws: HostError.place(.unknown)) { try await places.restore(removal.id) }

            let again = try await places.remove(repository.path)
            try await places.purge(again.id)
            #expect(try await !side.disk.exists(repository))
            let siblings = try await side.shell("ls -A", in: repository.deletingLastPathComponent())
            #expect(!siblings.contains(".drakkar-removed-"))
            await #expect(throws: HostError.place(.unknown)) { try await places.restore(again.id) }
        }
    }

    @Test(arguments: HostKind.allCases)
    func aBundleCarriesTheRepositoryToAnotherHost(kind: HostKind) async throws {
        try await Self.withMoveSides([kind, kind]) { sides in
            let (first, second) = (sides[0], sides[1])
            let repository = try await Self.makeRepository(on: first)
            let target = try await second.disk.makeFolder(named: "places")
                .appending(path: "deep/sundial", directoryHint: .isDirectory)
            let project = ProjectID()
            let stages = StageLog()
            let place = try await PlaceSend(from: first.client, to: second.client)
                .run(repository.path, as: project, to: target.path, origin: "git@example.com:dev/sundial.git") {
                    stages.add($0)
                }
            #expect(place.project == project)
            #expect(try await HostPlaces(client: second.client).list() == [place])
            let arrived = try #require(try await HostPlaces(client: second.client).info(target.path).repository)
            let left = try #require(try await HostPlaces(client: first.client).info(repository.path).repository)
            #expect(arrived.roots == left.roots)
            #expect(arrived.origin == "git@example.com:dev/sundial.git")
            let spike = try await first.git(["rev-parse", "spike"], in: repository)
            #expect(try await second.git(["rev-parse", "origin/spike"], in: target) == spike)
            #expect(try await second.git(["branch", "--show-current"], in: target) == "main\n")
            #expect(try await second.disk.exists(target.appending(path: "README.md")))
            #expect(stages.all.first == .packing)
        }
    }

    @Test(arguments: HostKind.allCases)
    func bundleBytesFromBeyondAnyFileEndAtOnce(kind: HostKind) async throws {
        try await Self.withMoveSide(kind) { side in
            let repository = try await Self.makeRepository(on: side)
            let places = HostPlaces(client: side.client)
            let id = UUID()
            _ = try await places.sendBundle(id, from: repository.path)
            var bytes = 0
            for try await chunk in try await places.bundleBytes(id, from: .max) { bytes += chunk.bytes.count }
            #expect(bytes == 0)
            try await places.dropBundle(id)
        }
    }

    @Test(arguments: HostKind.allCases)
    func aCloneTakesOnlyANetworksOriginAndLeavesNothingWhenItFails(kind: HostKind) async throws {
        try await Self.withMoveSide(kind) { side in
            let places = HostPlaces(client: side.client)
            let parent = try await side.disk.makeFolder(named: "places")
            let target = parent.appending(path: "sundial", directoryHint: .isDirectory).path
            let ignored: @Sendable (Double, String) -> Void = { _, _ in }
            await #expect(throws: HostError.place(.invalidPath)) { try await places.info("projects/sundial") }
            let local = [
                "/srv/git/sundial.git", "file:///srv/git/sundial.git", "--upload-pack=touch /tmp/x", "ext::sh",
            ]
            for origin in local {
                await #expect(throws: HostError.place(.invalidOrigin)) {
                    _ = try await places.clone(ProjectID(), origin: origin, at: target, progress: ignored)
                }
            }
            // Nothing answers on the port: git fails, and the folder it began goes.
            do {
                let origin = "git://127.0.0.1:9/sundial.git"
                _ = try await places.clone(ProjectID(), origin: origin, at: target, progress: ignored)
                Issue.record("A clone of an origin nobody serves made a place")
            } catch HostError.place(.originUnreachable), HostError.place(.failed) {
            }
            #expect(try await !side.disk.exists(URL(filePath: target)))
            #expect(try await places.list().isEmpty)

            let notes = URL(filePath: target).appending(path: "notes.txt")
            try await side.disk.write("mine\n", to: notes)
            await #expect(throws: HostError.place(.folderTaken)) {
                let origin = "https://example.com/dev/sundial.git"
                _ = try await places.clone(ProjectID(), origin: origin, at: target, progress: ignored)
            }
            #expect(try await side.disk.exists(notes))
            // A file at the path is no folder to clone into: it is refused, not taken away by the failed clone.
            await #expect(throws: HostError.place(.folderTaken)) {
                let origin = "git://127.0.0.1:9/sundial.git"
                _ = try await places.clone(ProjectID(), origin: origin, at: notes.path, progress: ignored)
            }
            #expect(try await side.disk.read(notes) == Data("mine\n".utf8))

            // A clone into an empty folder already there leaves the folder when it fails.
            let empty = parent.appending(path: "empty", directoryHint: .isDirectory)
            try await side.disk.makeFolders(empty)
            do {
                let origin = "git://127.0.0.1:9/sundial.git"
                _ = try await places.clone(ProjectID(), origin: origin, at: empty.path, progress: ignored)
                Issue.record("A clone of an origin nobody serves made a place")
            } catch HostError.place(.originUnreachable), HostError.place(.failed) {
            }
            #expect(try await side.disk.exists(empty))
            #expect(try await side.shell("ls -A", in: empty).isEmpty)
        }
    }

    @Test(arguments: HostKind.allCases)
    func aFolderThatCameToThePathWhileAReceiptRanStaysWhenItFails(kind: HostKind) async throws {
        try await Self.withMoveSide(kind) { side in
            let places = HostPlaces(client: side.client)
            let parent = try await side.disk.makeFolder(named: "places")
            let target = parent.appending(path: "sundial", directoryHint: .isDirectory)
            let bundle = PlaceBundle(size: 4 << 20, sha256: String(repeating: "0", count: 64))
            let streams = try await places.receiveBundle(
                UUID(),
                project: ProjectID(),
                at: target.path,
                origin: nil,
                bundle: bundle
            )
            var answer = PlaceAnswer(streams.inbound)
            let piece = [UInt8](repeating: 7, count: DataChunk.maximumBytes)
            var sent: UInt64 = 0
            while sent < 1 << 20 {
                try await streams.outbound.write(piece, at: sent)
                sent += UInt64(piece.count)
            }
            #expect(try await answer.next() == .received(1 << 20))

            let notes = target.appending(path: "notes.txt")
            try await side.disk.write("mine\n", to: notes)
            try await streams.outbound.write([], at: sent, flags: .end)
            #expect(try await answer.last() == .failed(.offline))
            #expect(try await side.disk.read(notes) == Data("mine\n".utf8))
            #expect(try await !side.shell("ls -A", in: parent).contains(".drakkar-making-"))
            #expect(try await places.list().isEmpty)
        }
    }
}

/// The lines of a `places.receiveBundle` answer, one at a time.
private struct PlaceAnswer {
    private let stream: InboundStream
    private var chunks: InboundStream.Iterator
    private var pending: [UInt8] = []

    init(_ stream: InboundStream) {
        self.stream = stream
        chunks = stream.makeAsyncIterator()
    }

    /// The next line; `nil` once the answer ended.
    mutating func next() async throws -> PlaceLine? {
        while true {
            if let newline = pending.firstIndex(of: UInt8(ascii: "\n")) {
                let line = Array(pending[..<newline])
                pending.removeSubrange(...newline)
                return try RPCCoding.decoder.decode(PlaceLine.self, from: Data(line))
            }
            guard let chunk = try await chunks.next() else { return nil }
            pending += chunk.bytes
            await stream.processed(chunk)
            if chunk.flags.contains(.end), pending.isEmpty { return nil }
        }
    }

    /// The last line.
    mutating func last() async throws -> PlaceLine? {
        var last: PlaceLine?
        while let line = try await next() { last = line }
        return last
    }
}

/// The stages a send went through, in order.
private final class StageLog: Sendable {
    private let stages = Mutex<[PlaceSendStage]>([])

    func add(_ stage: PlaceSendStage) {
        stages.withLock { $0.append(stage) }
    }

    var all: [PlaceSendStage] { stages.withLock { $0 } }
}
