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

    package func load() -> MachineList {
        do {
            guard let data = try JSONFile.read(url) else { return MachineList() }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(MachineList.self, from: data)
        } catch {
            Self.log.error("machines.json does not read: \(String(describing: error), privacy: .private)")
            // Kept for a fix by hand: the next save would erase it.
            _ = JSONFile.setAside(url)
            return MachineList()
        }
    }

    package func save(_ list: MachineList) throws(PersistenceError) {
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
