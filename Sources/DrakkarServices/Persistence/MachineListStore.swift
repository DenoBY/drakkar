import DrakkarCore
import DrakkarLocalFiles
import DrakkarModel
import Foundation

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
/// A list of another layout, or one that cannot be read, is not written over in this run: the Mac goes by the id it
/// names, without servers. A server that does not read costs only itself, and a save keeps it with the keys this
/// Drakkar does not know: a newer one may have written them.
package actor FileMachineList: MachineListStore {
    private let url: URL
    /// The file on disk is of another layout or cannot be read: this run must not replace it.
    private var keepsFile = false
    /// The list as the file held it, which a save writes over.
    private var onDisk: [String: JSONValue] = [:]
    private static let log = DrakkarLog(.machines)

    /// Creates the store; nothing is read until asked.
    ///
    /// - Parameter folder: Drakkar's data folder.
    package init(folder: AppSupportFolder) {
        url = folder.file("machines.json")
    }

    package func load() -> MachineList {
        switch Self.read(url) {
        case .none: return MachineList()
        case .list(let list, let file):
            onDisk = file
            return list
        case .leftAsItIs(let client):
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
        case .list(let list, _): return list.client
        case .leftAsItIs(let client?): return client
        case .leftAsItIs(nil): return MachineList().client
        case .none: break
        }
        let list = MachineList()
        do throws(PersistenceError) {
            try write(list, to: url)
        } catch {
            log.error("machines.json not written", error: error)
        }
        return list.client
    }

    /// What `url` holds.
    private enum Read {
        /// The list, and the file's object it was read from.
        case list(MachineList, file: [String: JSONValue])
        /// A file this run must not replace: a list of another layout, one that cannot be read or a broken one that
        /// could not be set aside; with the id it names when it names one.
        case leftAsItIs(client: String?)
    }

    /// The list in `url`; `nil` without a file, and for a broken one without an id, which is set aside first.
    private static func read(_ url: URL) -> Read? {
        let data: Data
        do {
            guard let read = try JSONFile.read(url) else { return nil }
            data = read
        } catch {
            log.error("machines.json cannot be read; left as it is", error: error)
            return .leftAsItIs(client: nil)
        }
        let header: Header
        do {
            header = try JSONDecoder().decode(Header.self, from: data)
        } catch {
            log.error("machines.json does not read", error: error)
            return setAside(url)
        }
        guard header.version == MachineList.currentVersion else {
            log.error("machines.json is of layout \(header.version ?? 1); left as it is")
            return .leftAsItIs(client: header.client)
        }
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let body = try decoder.decode(Body.self, from: data)
            let file = try JSONDecoder().decode([String: JSONValue].self, from: data)
            let servers = body.servers.compactMap(\.value)
            if servers.count < body.servers.count {
                log.error("machines.json has \(body.servers.count - servers.count) servers that do not read")
            }
            return .list(MachineList(client: body.client, servers: servers), file: file)
        } catch {
            log.error("machines.json does not read", error: error)
            // The id it names is this Mac's on the servers' hosts: a new one would make it a stranger there.
            guard let client = header.client else { return setAside(url) }
            return .leftAsItIs(client: client)
        }
    }

    /// Moves a broken list aside, kept for a fix by hand: the next save would erase it.
    private static func setAside(_ url: URL) -> Read? {
        BrokenFile.setAside(url) != nil ? nil : .leftAsItIs(client: nil)
    }

    package func save(_ list: MachineList) throws(PersistenceError) {
        guard !keepsFile else { return }
        onDisk = try Self.write(list, over: onDisk, to: url)
    }

    /// Writes `list` over the `file` it replaces.
    ///
    /// - Returns: The object written.
    @discardableResult
    private static func write(
        _ list: MachineList,
        over file: [String: JSONValue] = [:],
        to url: URL
    ) throws(PersistenceError) -> [String: JSONValue] {
        let written: [String: JSONValue]
        let data: Data
        do {
            written = try object(of: list, over: file)
            data = try encoder().encode(written)
        } catch {
            throw .writeFailed(path: url.path(percentEncoded: false), reason: error.localizedDescription)
        }
        try JSONFile.write(data, to: url)
        return written
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    /// `list` as the file's object, over the `file` it replaces: keys this Drakkar does not know stay, in the list
    /// and in each server it reads, and so do the servers it does not read, unless the list has one of their name.
    ///
    /// A value of a server stays as the file has it while it is what this Drakkar read of it, so a member or a case
    /// of a newer one inside, such as in its proxy, is not lost.
    private static func object(of list: MachineList, over file: [String: JSONValue]) throws -> [String: JSONValue] {
        let encoded = try JSONDecoder().decode([String: JSONValue].self, from: encoder().encode(list))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var readable: [String: (file: [String: JSONValue], read: [String: JSONValue])] = [:]
        var unreadable: [JSONValue] = []
        for entry in file["servers"]?.arrayValue ?? [] {
            if let object = entry.objectValue,
                let server = try? decoder.decode(SavedServer.self, from: JSONEncoder().encode(entry)),
                let read = try? JSONDecoder().decode([String: JSONValue].self, from: encoder().encode(server))
            {
                readable[server.name] = (object, read)
            } else {
                unreadable.append(entry)
            }
        }
        let names = Set(list.servers.map(\.name))
        let servers = zip(list.servers, encoded["servers"]?.arrayValue ?? []).map { server, entry -> JSONValue in
            guard let before = readable[server.name], let object = entry.objectValue else { return entry }
            let known = Set(Mirror(reflecting: server).children.compactMap(\.label))
            var merged = before.file.filter { !known.contains($0.key) }
            for (key, value) in object {
                merged[key] = before.read[key] == value ? before.file[key] ?? value : value
            }
            return .object(merged)
        }
        let kept = unreadable.filter { entry in entry["name"]?.stringValue.map { !names.contains($0) } ?? true }
        var object = file.merging(encoded) { _, new in new }
        object["servers"] = .array(servers + kept)
        return object
    }

    /// What every layout of the list has.
    private struct Header: Decodable {
        var version: Int?
        var client: String?
    }

    /// The list of this layout, each server read apart.
    private struct Body: Decodable {
        var client: String
        var servers: [Lossy<SavedServer>]
    }
}
