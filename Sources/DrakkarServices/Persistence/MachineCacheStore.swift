import DrakkarLocalFiles
import DrakkarModel
import Foundation

/// What this Mac last knew of a machine, for while it does not answer: the places of its projects with their
/// workspaces, as the sidebar listed them, the Review notes written meanwhile, its Inbox, its automations, and how far
/// this Mac read its notices.
///
/// Never taken for the truth: the server's own answer replaces it as soon as it answers. The notes are the one
/// exception: they wait here for the server, which takes them when it answers.
package struct MachineCache: Codable, Sendable, Hashable {
    /// The layout this Drakkar writes.
    package static let currentVersion = 6
    /// The layouts this Drakkar reads: 5 differs only by the Review notes Send gave agents, which it lacks.
    package static let readableVersions = 5...currentVersion

    /// The layout the file was written in; a file of a layout outside ``readableVersions`` is not read.
    package var version: Int
    package var places: [PlaceSnapshot]
    /// The place in the machine's journal of notices this Mac read up to; `nil` before it read any.
    package var notices: NoticePlace?
    /// The machine's Inbox as last read, newest first; `nil` when it was never read.
    package var inbox: [InboxItem]?
    /// The machine's automations as last read, by their folders' names; `nil` when they were never read.
    package var automations: [AutomationEntry]?
    /// The moves whose machine kept its copy that the bell told of, so each is told once; this Mac's cache keeps them.
    package var toldStayedMoves: [UUID]?

    package init(
        places: [PlaceSnapshot] = [],
        notices: NoticePlace? = nil,
        inbox: [InboxItem]? = nil,
        automations: [AutomationEntry]? = nil,
        toldStayedMoves: [UUID]? = nil
    ) {
        version = Self.currentVersion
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

    private enum CodingKeys: String, CodingKey {
        case version, places, notices, inbox, automations, toldStayedMoves
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        places = try container.decodeIfPresent([PlaceSnapshot].self, forKey: .places) ?? []
        notices = try container.decodeIfPresent(NoticePlace.self, forKey: .notices)
        inbox = try container.decodeIfPresent([InboxItem].self, forKey: .inbox)
        automations = try container.decodeIfPresent([AutomationEntry].self, forKey: .automations)
        toldStayedMoves = try container.decodeIfPresent([UUID].self, forKey: .toldStayedMoves)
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
    /// The copies whose notes, still among ``notes``, go to their agent once the server answers, as Drakkar wrote
    /// them before the notes Send gave waited in the agent's pane (``waiting``); empty in what this Drakkar writes.
    package var queued: [String]
    /// The notes Send gave agents of the place while the server did not answer: they go to them once it does.
    package var waiting: [WaitingReviewNotes]

    package init(
        base: [String: CopyReviewNotes],
        notes: [String: CopyReviewNotes],
        queued: [String] = [],
        waiting: [WaitingReviewNotes] = []
    ) {
        self.base = base
        self.notes = notes
        self.queued = queued
        self.waiting = waiting
    }

    private enum CodingKeys: String, CodingKey {
        case base, notes, queued, waiting
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        base = try container.decodeIfPresent([String: CopyReviewNotes].self, forKey: .base) ?? [:]
        notes = try container.decodeIfPresent([String: CopyReviewNotes].self, forKey: .notes) ?? [:]
        queued = try container.decodeIfPresent([String].self, forKey: .queued) ?? []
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
}

/// What this Mac last knew of each machine, in `machines/<host id>/cache.json` of the data folder.
package actor FileMachineCache: MachineCacheStoring {
    private let folder: URL
    /// Servers whose cache is of another layout or cannot be read: this run must not write over the notes it may hold.
    private var keptFiles: Set<HostID> = []
    private static let log = DrakkarLog(.machines)

    /// - Parameter folder: Drakkar's data folder.
    package init(folder: AppSupportFolder) {
        self.folder = folder.url.appending(path: "machines", directoryHint: .isDirectory)
    }

    package func load(_ host: HostID) -> MachineCache? {
        guard let url = url(of: host) else { return nil }
        let data: Data
        do {
            guard let read = try JSONFile.read(url) else { return nil }
            data = read
        } catch {
            Self.log.error("A server's cache cannot be read; left as it is", error: error)
            keptFiles.insert(host)
            return nil
        }
        // The layout first: the rest of a file of another layout may not decode at all.
        if let header = try? JSONDecoder().decode(Header.self, from: data),
            !MachineCache.readableVersions.contains(header.version)
        {
            Self.log.error("A server's cache is of layout \(header.version); left as it is")
            keptFiles.insert(host)
            return nil
        }
        do {
            var cache = try JSONDecoder().decode(MachineCache.self, from: data)
            // Written back in this layout: an earlier Drakkar must not read it and drop what it does not know.
            cache.version = MachineCache.currentVersion
            return cache
        } catch {
            // The server's answer makes a new copy, but the notes it may hold have no other.
            Self.log.error("A server's cache does not read", error: error)
            if BrokenFile.setAside(url) == nil { keptFiles.insert(host) }
            return nil
        }
    }

    private struct Header: Decodable {
        var version: Int
    }

    package func save(_ cache: MachineCache, for host: HostID) {
        guard let url = url(of: host), !keptFiles.contains(host) else { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(cache)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try AtomicFile.write(data, to: url)
        } catch {
            Self.log.error("A server's cache not written", error: error)
        }
    }

    /// The cache of `host`; `nil` for an id that is no plain folder name.
    private func url(of host: HostID) -> URL? {
        let name = host.rawValue
        guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/") else { return nil }
        return folder.appending(path: name, directoryHint: .isDirectory).appending(path: "cache.json")
    }
}
