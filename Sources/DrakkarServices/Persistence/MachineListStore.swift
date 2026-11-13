import DrakkarCore
import Foundation
import os

/// Where this Mac keeps its machine list.
package protocol MachineListStore: Sendable {
    /// Reads the list; a missing file gives a new list with a new client id, a broken one is set aside first.
    ///
    /// - Returns: The list.
    func load() async -> MachineList

    /// Replaces the saved list.
    ///
    /// - Throws: `PersistenceError.writeFailed`.
    func save(_ list: MachineList) async throws(PersistenceError)
}

/// ``MachineListStore`` on `machines.json` in the data folder.
///
/// A list of another layout is not read and not written over in this run: the Mac goes by the id it names, without
/// servers.
package actor FileMachineList: MachineListStore {
    private let url: URL
    /// The file on disk is of another layout: this run must not replace it.
    private var keepsFile = false
    private static let log = Logger(subsystem: "dev.drakkar", category: "machines")

    /// Creates the store; nothing is read until asked.
    ///
    /// - Parameter folder: Drakkar's data folder.
    package init(folder: AppSupportFolder) {
        url = folder.file("machines.json")
    }

    package func load() -> MachineList {
        switch Self.read(url) {
        case .none: return MachineList()
        case .list(let list): return list
        case .otherLayout(let client):
            keepsFile = true
            return MachineList(client: client ?? UUID().uuidString)
        }
    }

    /// The id this Mac goes by, its host's and its client's on the servers' hosts, the same on every launch.
    ///
    /// Read before the host of this Mac starts: a list without a file is written at once with a new id, which the
    /// store then reads too.
    ///
    /// - Parameter folder: Drakkar's data folder.
    /// - Returns: The id.
    package static func thisMacId(in folder: AppSupportFolder) -> String {
        let url = folder.file("machines.json")
        switch read(url) {
        case .list(let list): return list.client
        case .otherLayout(let client?): return client
        case .otherLayout(nil): return MachineList().client
        case .none: break
        }
        let list = MachineList()
        do throws(PersistenceError) {
            try write(list, to: url)
        } catch {
            log.error("machines.json not written: \(String(describing: error), privacy: .private)")
        }
        return list.client
    }

    /// What `url` holds.
    private enum Read {
        case list(MachineList)
        /// A list of another layout, and the id it names when it names one.
        case otherLayout(client: String?)
    }

    /// The list in `url`; `nil` without a file, and for one that does not read, which is set aside first.
    private static func read(_ url: URL) -> Read? {
        do {
            guard let data = try JSONFile.read(url) else { return nil }
            let header = try JSONDecoder().decode(Header.self, from: data)
            guard header.version == MachineList.currentVersion else {
                log.error("machines.json is of layout \(header.version ?? 1, privacy: .public); left as it is")
                return .otherLayout(client: header.client)
            }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return .list(try decoder.decode(MachineList.self, from: data))
        } catch {
            log.error("machines.json does not read: \(String(describing: error), privacy: .private)")
            // Kept for a fix by hand: the next save would erase it.
            _ = JSONFile.setAside(url)
            return nil
        }
    }

    package func save(_ list: MachineList) throws(PersistenceError) {
        guard !keepsFile else { return }
        try Self.write(list, to: url)
    }

    private static func write(_ list: MachineList, to url: URL) throws(PersistenceError) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        let data: Data
        do {
            data = try encoder.encode(list)
        } catch {
            throw .writeFailed(path: url.path(percentEncoded: false), reason: error.localizedDescription)
        }
        try JSONFile.write(data, to: url)
    }

    /// What every layout of the list has.
    private struct Header: Decodable {
        var version: Int?
        var client: String?
    }
}
