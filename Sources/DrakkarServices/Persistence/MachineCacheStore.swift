import DrakkarLocalFiles
import DrakkarModel
import Foundation

/// What this Mac last knew of a machine, for while it does not answer: the places of its projects with their
/// workspaces, as the sidebar listed them, the Review notes written meanwhile, its Inbox, its automations, and how far
/// this Mac read its notices.
///
/// Never taken for the truth: the server's own answer replaces it as soon as it answers. The notes are the one
/// exception: they wait here for the server, which takes them when it answers, and are kept apart from the cache
/// (``FileMachineCache``).
package struct MachineCache: Sendable, Hashable {
    package var places: [PlaceSnapshot]
    /// The place in the machine's journal of notices this Mac read up to; `nil` before it read any.
    package var notices: NoticePlace?
    /// The machine's Inbox as last read, newest first; `nil` when it was never read.
    package var inbox: [InboxItem]?
    /// The machine's automations as last read, by their folders' names; `nil` when they were never read.
    package var automations: [AutomationEntry]?
    /// The moves whose machine kept its copy that the bell told of, so each is told once; this Mac's `seen.json` keeps
    /// them.
    package var toldStayedMoves: [UUID]?

    package init(
        places: [PlaceSnapshot] = [],
        notices: NoticePlace? = nil,
        inbox: [InboxItem]? = nil,
        automations: [AutomationEntry]? = nil,
        toldStayedMoves: [UUID]? = nil
    ) {
        self.places = places
        self.notices = notices
        self.inbox = inbox
        self.automations = automations
        self.toldStayedMoves = toldStayedMoves
    }

    /// This cache as read, with what `newer` holds over it: its places by their roots, the place in the notices, the
    /// Inbox, the automations and the moves told of when it has them.
    package func overlaid(with newer: MachineCache) -> MachineCache {
        var merged = self
        let roots = Set(newer.places.map(\.root))
        merged.places = newer.places + places.filter { !roots.contains($0.root) }
        merged.notices = newer.notices ?? notices
        merged.inbox = newer.inbox ?? inbox
        merged.automations = newer.automations ?? automations
        merged.toldStayedMoves = newer.toldStayedMoves ?? toldStayedMoves
        return merged
    }
}

/// A place in a machine's journal of notices: the journal, and the last place in it read.
package struct NoticePlace: Codable, Sendable, Hashable {
    package var journal: UUID
    package var seq: UInt64

    package init(journal: UUID, seq: UInt64) {
        self.journal = journal
        self.seq = seq
    }
}

/// A project's place on a server as its store last read it.
package struct PlaceSnapshot: Codable, Sendable, Hashable {
    /// The place's folder there.
    package var root: String
    /// The server's home folder then, which a Location starting with `~/` names there.
    package var home: String
    /// The main checkout's branch.
    package var branch: String?
    package var additions: Int
    package var deletions: Int
    /// The workspaces, parents before their children.
    package var workspaces: [CopySnapshot]
    /// Review's notes written while the server did not answer; `nil` when none wait for it.
    package var heldNotes: HeldReviewNotes?
    /// The sessions of the place's folders as the Sessions list last read them; `nil` when it never did.
    package var sessions: [SessionSummary]?

    package init(
        root: String,
        home: String,
        branch: String?,
        additions: Int = 0,
        deletions: Int = 0,
        workspaces: [CopySnapshot] = [],
        heldNotes: HeldReviewNotes? = nil,
        sessions: [SessionSummary]? = nil
    ) {
        self.root = root
        self.home = home
        self.branch = branch
        self.additions = additions
        self.deletions = deletions
        self.workspaces = workspaces
        self.heldNotes = heldNotes
        self.sessions = sessions
    }

    private enum CodingKeys: String, CodingKey {
        case root, home, branch, additions, deletions, workspaces, heldNotes, sessions
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        root = try container.decode(String.self, forKey: .root)
        home = try container.decode(String.self, forKey: .home)
        branch = try container.decodeIfPresent(String.self, forKey: .branch)
        additions = try container.decode(Int.self, forKey: .additions)
        deletions = try container.decode(Int.self, forKey: .deletions)
        workspaces = try container.decode([CopySnapshot].self, forKey: .workspaces)
        heldNotes = try container.decodeIfPresent(HeldReviewNotes.self, forKey: .heldNotes)
        // Only a copy of what the server lists: one this Drakkar cannot read costs the list, not the place.
        sessions = (try? container.decodeIfPresent([SessionSummary].self, forKey: .sessions)) ?? nil
    }
}

/// Review's notes of a place this Mac holds while its server does not answer: what goes to the server once it does.
package struct HeldReviewNotes: Codable, Sendable, Hashable {
    /// The notes and drafts as the server last kept them: what goes to it is the change from these, so what other
    /// clients changed there stays.
    package var base: [String: CopyReviewNotes]
    /// The notes and drafts now, by the normalized path of their copy.
    package var notes: [String: CopyReviewNotes]
    /// The notes Send gave agents of the place while the server did not answer: they go to them once it does.
    package var waiting: [WaitingReviewNotes]

    package init(
        base: [String: CopyReviewNotes],
        notes: [String: CopyReviewNotes],
        waiting: [WaitingReviewNotes] = []
    ) {
        self.base = base
        self.notes = notes
        self.waiting = waiting
    }

    package var unsentCount: Int {
        let written = notes.reduce(0) { count, copy in
            let onServer = Set(base[copy.key]?.notes ?? [])
            return count + copy.value.notes.count { !onServer.contains($0) }
        }
        return waiting.reduce(written) { $0 + $1.notes.count }
    }

    private enum CodingKeys: String, CodingKey {
        case base, notes, waiting
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        base = try container.decodeIfPresent([String: CopyReviewNotes].self, forKey: .base) ?? [:]
        notes = try container.decodeIfPresent([String: CopyReviewNotes].self, forKey: .notes) ?? [:]
        // Notes this Drakkar cannot read cost only their own wait.
        waiting = try container.decodeEachIfPresent(WaitingReviewNotes.self, forKey: .waiting) ?? []
    }
}

/// Review's notes Send gave an agent whose server did not answer: they wait in its pane until the server does.
package struct WaitingReviewNotes: Codable, Sendable, Hashable {
    /// The copy the notes were written on, by its normalized path.
    package var copy: String
    /// The agent's pane; `nil` for the copy's running agent, as the notes a Drakkar queued before were.
    package var pane: UUID?
    /// The notes, in the order they were sent.
    package var notes: [LineNote]

    package init(copy: String, pane: UUID?, notes: [LineNote]) {
        self.copy = copy
        self.pane = pane
        self.notes = notes
    }
}

/// A workspace of a place as its row last showed it.
package struct CopySnapshot: Codable, Sendable, Hashable {
    package var path: String
    package var folderName: String
    package var branch: String?
    package var additions: Int
    package var deletions: Int

    package init(path: String, folderName: String, branch: String?, additions: Int, deletions: Int) {
        self.path = path
        self.folderName = folderName
        self.branch = branch
        self.additions = additions
        self.deletions = deletions
    }
}

/// Where this Mac keeps what it last knew of each server.
package protocol MachineCacheStoring: Sendable {
    /// Returns what was kept of the server `host`; `nil` when nothing was, or it does not read.
    func load(_ host: HostID) async -> MachineCache?
    /// Keeps `cache` for the server `host` in place of what was.
    func save(_ cache: MachineCache, for host: HostID) async
    func forget(_ host: HostID) async
}

/// What this Mac last knew of each machine, in `machines/<host id>/` of the data folder: the cache in `cache.json`,
/// the notes held for its places in `held-notes.json`, what this Mac read and told of it in `seen.json`.
package actor FileMachineCache: MachineCacheStoring {
    private static let foldersName = "machines"

    private let folder: URL
    /// The files of each server this run must not write over: of another layout, unreadable, or the source of a split
    /// not yet written apart.
    private var keptFiles: [HostID: Set<Part>] = [:]
    private static let log = DrakkarLog(.machines)

    /// One of a machine's files.
    enum Part: Hashable, CaseIterable {
        case cache, heldNotes, seen
    }

    /// - Parameter folder: Drakkar's data folder.
    package init(folder: AppSupportFolder) {
        self.folder = folder.url.appending(path: Self.foldersName, directoryHint: .isDirectory)
    }

    package func load(_ host: HostID) -> MachineCache? {
        guard let folder = folder(of: host) else { return nil }
        var kept = Set<Part>()
        defer { keptFiles[host] = kept }
        // The parts split off v0.4.0's cache are read, and written apart, before the cache can be written over.
        let held = content(of: heldNotesFile(in: folder), part: .heldNotes, kept: &kept)?.content
        let seen = content(of: seenFile(in: folder), part: .seen, kept: &kept)?.content
        let read = content(of: cacheFile(in: folder), part: .cache, kept: &kept)
        let cache = read?.content
        // A cache from before the split may still be the only copy of the part not read.
        if let read, read.version < MachineCacheFile.Versions.v7.rawValue, !kept.isDisjoint(with: [.heldNotes, .seen]) {
            kept.insert(.cache)
        }
        guard held != nil || seen != nil || cache != nil else { return nil }
        var places = (cache?.places ?? []).map { place in
            var place = place
            place.heldNotes = nil
            return place
        }
        for heldPlace in held?.places ?? [] {
            if let index = places.firstIndex(where: { $0.root == heldPlace.root }) {
                places[index].heldNotes = heldPlace.notes
            } else {
                places.append(
                    PlaceSnapshot(root: heldPlace.root, home: heldPlace.home, branch: nil, heldNotes: heldPlace.notes)
                )
            }
        }
        return MachineCache(
            places: places,
            notices: seen?.notices,
            inbox: cache?.inbox,
            automations: cache?.automations,
            toldStayedMoves: seen?.toldStayedMoves
        )
    }

    package func save(_ cache: MachineCache, for host: HostID) {
        guard let folder = folder(of: host) else { return }
        let kept = keptFiles[host] ?? []
        let held = HeldNotesFile(
            places: cache.places.compactMap { place in
                place.heldNotes.map { HeldNotesFile.Place(root: place.root, home: place.home, notes: $0) }
            }
        )
        let seen = SeenFile(notices: cache.notices, toldStayedMoves: cache.toldStayedMoves)
        let places = cache.places.map { place in
            var place = place
            place.heldNotes = nil
            return place
        }
        var userDataWritten = true
        if !kept.contains(.heldNotes) { userDataWritten = write(held, to: heldNotesFile(in: folder)) }
        if !kept.contains(.seen) { userDataWritten = write(seen, to: seenFile(in: folder)) && userDataWritten }
        // Until the notes and what was seen are in their own files, the old cache may be the only copy of them.
        guard userDataWritten, !kept.contains(.cache) else { return }
        _ = write(
            MachineCacheFile(places: places, inbox: cache.inbox, automations: cache.automations),
            to: cacheFile(in: folder)
        )
    }

    package func forget(_ host: HostID) {
        keptFiles[host] = nil
        // A link in place of either folder may lead out of the data folder.
        guard let folder = folder(of: host), Self.isFolder(self.folder), Self.isFolder(folder) else { return }
        do {
            try FileManager.default.removeItem(atPath: PathKey.plain(folder))
            Self.log.notice("What was kept of a server was removed", detail: host.rawValue)
        } catch {
            Self.log.error("What was kept of a server was not removed", error: error, context: host.rawValue)
        }
    }

    static func hosts(in folder: AppSupportFolder) -> [HostID] {
        let machines = folder.url.appending(path: foldersName, directoryHint: .isDirectory)
        guard isFolder(machines) else { return [] }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: PathKey.plain(machines))) ?? []
        return names.map(HostID.init(rawValue:))
    }

    private static func isFolder(_ url: URL) -> Bool {
        let kind = try? FileManager.default.attributesOfItem(atPath: PathKey.plain(url))[.type] as? FileAttributeType
        return kind == .typeDirectory
    }

    /// The content of `file` and the version it was read at, written at once when it came from the file it was split
    /// off; `nil` with `part` kept when the file must be left as it is.
    private func content<Content>(
        of file: VersionedFile<Content>,
        part: Part,
        kept: inout Set<Part>
    ) -> (content: Content, version: Int)? {
        let name = file.url.lastPathComponent
        let (found, fromSplit) = file.readNotingSplit()
        switch found {
        case .missing:
            return nil
        case .content(let content, let version):
            guard fromSplit, !write(content, to: file) else { return (content, version) }
            // The file it came from must stay until this one is written; a save tries this one again.
            kept.insert(.cache)
            return (content, version)
        case .unreadable(let reason):
            Self.log.error("A server's \(name) cannot be read; left as it is", detail: reason)
        case .newer(let version), .older(let version):
            Self.log.error("A server's \(name) is of layout \(version); left as it is")
        case .broken(let error):
            Self.log.error("A server's \(name) does not read", error: error)
            if file.setAside() != nil { return nil }
        }
        kept.insert(part)
        return nil
    }

    /// Writes `content` to `file`; false when it was not written.
    private func write<Content>(_ content: Content, to file: VersionedFile<Content>) -> Bool {
        do throws(VersionedFileError) {
            try file.write(content)
            return true
        } catch {
            Self.log.error("A server's \(file.url.lastPathComponent) not written", error: error)
            return false
        }
    }

    /// The cache of the server whose files are in `folder`, `{"version": 8, …}` on one line with keys sorted.
    func cacheFile(in folder: URL) -> VersionedFile<MachineCacheFile> {
        VersionedFile(
            url: folder.appending(path: "cache.json"),
            versions: MachineCacheFile.Versions.self,
            coding: Self.coding
        )
    }

    /// The notes held for the server whose files are in `folder`, split off its cache.
    func heldNotesFile(in folder: URL) -> VersionedFile<HeldNotesFile> {
        VersionedFile(
            url: folder.appending(path: "held-notes.json"),
            versions: HeldNotesFile.Versions.self,
            coding: Self.coding,
            splitFrom: Self.splitFrom(in: folder)
        )
    }

    /// What this Mac read and told of the server whose files are in `folder`, split off its cache.
    func seenFile(in folder: URL) -> VersionedFile<SeenFile> {
        VersionedFile(
            url: folder.appending(path: "seen.json"),
            versions: SeenFile.Versions.self,
            coding: Self.coding,
            splitFrom: Self.splitFrom(in: folder)
        )
    }

    private static let coding = VersionedFileCoding(
        pretty: false,
        sortedKeys: true,
        escapesSlashes: true,
        dates: .iso8601Milliseconds
    )

    private static func splitFrom(in folder: URL) -> DataFileSplit {
        .init(folder.appending(path: "cache.json"), ownSince: MachineCacheFile.Versions.v7.rawValue)
    }

    /// The folder of the files of `host`; `nil` for an id that is no plain folder name.
    func folder(of host: HostID) -> URL? {
        let name = host.rawValue
        guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/") else { return nil }
        return folder.appending(path: name, directoryHint: .isDirectory)
    }
}
