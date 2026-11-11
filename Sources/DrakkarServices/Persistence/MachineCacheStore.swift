import DrakkarModel
import Foundation
import os

/// What this Mac last knew of a server, for while it does not answer: the places of its projects with their
/// workspaces, as the sidebar listed them.
///
/// Never taken for the truth: the server's own answer replaces it as soon as it answers.
package struct MachineCache: Codable, Sendable, Hashable {
    package var places: [PlaceSnapshot]

    package init(places: [PlaceSnapshot] = []) {
        self.places = places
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

    package init(
        root: String,
        home: String,
        branch: String?,
        additions: Int = 0,
        deletions: Int = 0,
        workspaces: [CopySnapshot] = []
    ) {
        self.root = root
        self.home = home
        self.branch = branch
        self.additions = additions
        self.deletions = deletions
        self.workspaces = workspaces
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

/// What this Mac last knew of each server, in `machines/<host id>/cache.json` of the data folder.
package actor FileMachineCache: MachineCacheStoring {
    private let folder: URL
    private static let log = Logger(subsystem: "dev.drakkar", category: "machines")

    /// - Parameter folder: Drakkar's data folder.
    package init(folder: AppSupportFolder) {
        self.folder = folder.url.appending(path: "machines", directoryHint: .isDirectory)
    }

    package func load(_ host: HostID) -> MachineCache? {
        guard let url = url(of: host), let data = try? Data(contentsOf: url) else { return nil }
        do {
            return try JSONDecoder().decode(MachineCache.self, from: data)
        } catch {
            // Only a copy: the server's answer makes a new one.
            Self.log.error("A server's cache does not read: \(String(describing: error), privacy: .private)")
            return nil
        }
    }

    package func save(_ cache: MachineCache, for host: HostID) {
        guard let url = url(of: host) else { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(cache)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: url, options: .atomic)
        } catch {
            Self.log.error("A server's cache not written: \(String(describing: error), privacy: .private)")
        }
    }

    /// The cache of `host`; `nil` for an id that is no plain folder name.
    private func url(of host: HostID) -> URL? {
        let name = host.rawValue
        guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/") else { return nil }
        return folder.appending(path: name, directoryHint: .isDirectory).appending(path: "cache.json")
    }
}
