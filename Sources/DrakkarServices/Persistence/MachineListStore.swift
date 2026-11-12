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
package actor FileMachineList: MachineListStore {
    private let url: URL
    private static let log = Logger(subsystem: "dev.drakkar", category: "machines")

    /// Creates the store; nothing is read until asked.
    ///
    /// - Parameter folder: Drakkar's data folder.
    package init(folder: AppSupportFolder) {
        url = folder.file("machines.json")
    }

    /// Reads the list; one of an older layout is first kept as it is beside it, as `machines.v<version>.json`, then
    /// upgraded (``MachineList/upgraded()``) and written in the current layout.
    package func load() -> MachineList {
        guard let list = Self.read(url) else { return MachineList() }
        guard list.version < MachineList.currentVersion else { return list }
        let upgraded = list.upgraded()
        let kept = url.deletingLastPathComponent().appending(path: "machines.v\(list.version).json")
        do throws(PersistenceError) {
            // A copy kept before stays: it is of the list as the older Drakkar last wrote it.
            if !FileManager.default.fileExists(atPath: kept.path(percentEncoded: false)),
                let data = try JSONFile.read(url)
            {
                try JSONFile.write(data, to: kept)
            }
            try Self.write(upgraded, to: url)
        } catch {
            // The list goes on upgraded in memory; the next save writes it.
            Self.log.error("machines.json not upgraded: \(String(describing: error), privacy: .private)")
        }
        return upgraded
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
        if let list = read(url) { return list.client }
        let list = MachineList()
        do throws(PersistenceError) {
            try write(list, to: url)
        } catch {
            log.error("machines.json not written: \(String(describing: error), privacy: .private)")
        }
        return list.client
    }

    /// The list in `url`; `nil` without a file, and for one that does not read, which is set aside first.
    private static func read(_ url: URL) -> MachineList? {
        do {
            guard let data = try JSONFile.read(url) else { return nil }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(MachineList.self, from: data)
        } catch {
            log.error("machines.json does not read: \(String(describing: error), privacy: .private)")
            // Kept for a fix by hand: the next save would erase it.
            _ = JSONFile.setAside(url)
            return nil
        }
    }

    package func save(_ list: MachineList) throws(PersistenceError) {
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
}
