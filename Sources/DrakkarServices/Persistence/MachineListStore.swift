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
/// names, without servers. A server that does not read costs only itself, and a save keeps it as the file has it.
package actor FileMachineList: MachineListStore {
    private let url: URL
    /// The file on disk is of another layout or cannot be read: this run must not replace it.
    private var keepsFile = false
    /// The servers of the file that do not read, which a save keeps.
    private var unreadServers: [JSONValue] = []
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
        case .list(let list, let unread):
            unreadServers = unread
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

    /// The servers whose files outlived them in `folder`; none while the list leaves a doubt who is in it.
    ///
    /// Call it before ``thisMacId(in:)``, which begins a missing list anew: an empty one would name every server.
    package static func removedHosts(in folder: AppSupportFolder) -> [HostID] {
        guard case .content(let found, _) = stored(folder.file("machines.json")).readLeavingOlder(),
            found.unreadServers.isEmpty,
            let names = try? FileManager.default.contentsOfDirectory(atPath: PathKey.plain(folder.url)),
            !names.contains(where: isSetAside)
        else { return [] }
        let hosts = found.list.servers.compactMap(\.hostId)
        guard hosts.count == found.list.servers.count else { return [] }
        let listed = Set(hosts + [found.list.client])
        return FileMachineCache.hosts(in: folder).filter { !listed.contains($0.rawValue) }
    }

    private static func isSetAside(_ name: String) -> Bool {
        name.hasPrefix("machines.") && (name.contains(".broken") || name.contains(".old"))
    }

    /// What `url` holds.
    private enum Read {
        /// The list, and the servers of the file that do not read.
        case list(MachineList, unread: [JSONValue])
        /// A file this run must not replace: a list of another layout, one that cannot be read or a broken one that
        /// could not be set aside; with the id it names when it names one.
        case leftAsItIs(client: String?)
    }

    /// The list in `url`; `nil` without a file, and for a broken one without an id, which is set aside first.
    private static func read(_ url: URL) -> Read? {
        let data: Data
        do {
            guard let read = try WholeFile.read(url) else { return nil }
            data = read
        } catch {
            log.error("machines.json cannot be read; left as it is", error: error)
            return .leftAsItIs(client: nil)
        }
        // The id it names is this Mac's on the servers' hosts: a new one would make it a stranger there.
        let client = (try? JSONDecoder().decode(Header.self, from: data))?.client
        let file = stored(url)
        switch file.settlingOlder(file.decode(data)) {
        case .content(let stored, _):
            if !stored.unreadServers.isEmpty {
                log.error("machines.json has \(stored.unreadServers.count) servers that do not read")
            }
            return .list(stored.list, unread: stored.unreadServers)
        case .newer(let version), .older(let version):
            log.error("machines.json is of layout \(version); left as it is")
            return .leftAsItIs(client: client)
        case .broken(let error):
            log.error("machines.json does not read", error: error)
            guard let client else { return setAside(url) }
            return .leftAsItIs(client: client)
        case .missing:
            return client.map { keepClient($0, setAsideFrom: url) }
        case .unreadable:
            return .leftAsItIs(client: client)
        }
    }

    /// A new list in `url` with the id the list set aside as older named: it stays this Mac's on the servers.
    private static func keepClient(_ client: String, setAsideFrom url: URL) -> Read {
        let list = MachineList(client: client)
        do throws(PersistenceError) {
            try write(list, to: url)
            return .list(list, unread: [])
        } catch {
            log.error("machines.json not written", error: error)
            return .leftAsItIs(client: client)
        }
    }

    /// Moves a broken list aside, kept for a fix by hand: the next save would erase it.
    private static func setAside(_ url: URL) -> Read? {
        stored(url).setAside() != nil ? nil : .leftAsItIs(client: nil)
    }

    package func save(_ list: MachineList) throws(PersistenceError) {
        guard !keepsFile else { return }
        let names = Set(list.servers.map(\.name))
        unreadServers.removeAll { entry in entry["name"]?.stringValue.map(names.contains) ?? false }
        try Self.write(list, keeping: unreadServers, to: url)
    }

    /// Writes `list`, with the servers of the file that do not read after its own.
    private static func write(
        _ list: MachineList,
        keeping unread: [JSONValue] = [],
        to url: URL
    ) throws(PersistenceError) {
        var written: [String: JSONValue]
        do {
            written = try JSONDecoder().decode([String: JSONValue].self, from: encoder().encode(list))
        } catch {
            throw .writeFailed(path: url.path(percentEncoded: false), reason: ErrorText.of(error))
        }
        written["servers"] = .array((written["servers"]?.arrayValue ?? []) + unread)
        do throws(VersionedFileError) {
            try stored(url).write(Stored(object: written))
        } catch {
            throw PersistenceError(writing: url, error)
        }
    }

    /// The file: `{"version": 3, …}`, indented, keys sorted, ISO 8601 dates.
    static func stored(_ url: URL) -> VersionedFile<Stored> {
        VersionedFile(url: url, versions: Versions.self)
    }

    /// 2 keeps each server's consent to sync connections as the user gave it; 3 keeps what it has of each of its agents
    /// apart, where 2 knew Claude Code alone.
    private enum Versions: Int, DataFileVersions {
        case v2 = 2
        case v3

        static let kind = DataFileKind.userData

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v2: Self.withAgents(file)
            case .v3: nil
            }
        }

        /// The one agent servers had in version 2.
        private static let onlyAgent = "claude"

        private static func withAgents(_ file: JSONValue) -> JSONValue? {
            guard var list = file.objectValue, let servers = list["servers"]?.arrayValue else { return file }
            list["servers"] = .array(servers.map(withAgents(ofServer:)))
            return .object(list)
        }

        private static func withAgents(ofServer entry: JSONValue) -> JSONValue {
            guard var server = entry.objectValue else { return entry }
            var agent: [String: JSONValue] = [:]
            agent["signInMethod"] = server.removeValue(forKey: "signInMethod")
            agent["tokenSince"] = server.removeValue(forKey: "tokenSince")
            agent["syncsInstructions"] = server.removeValue(forKey: "syncInstructions") ?? true
            server["setUpAgents"] = [onlyAgent: .object(agent)]
            if var known = server["known"]?.objectValue {
                var told: [String: JSONValue] = [:]
                told["version"] = known.removeValue(forKey: "claudeVersion")
                told["account"] = known.removeValue(forKey: "account")
                known["toldAgents"] = told.isEmpty ? [:] : [onlyAgent: .object(told)]
                server["known"] = .object(known)
            }
            return .object(server)
        }
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    /// The id every layout of the list names.
    private struct Header: Decodable {
        var client: String?
    }

    /// The list of this layout, each server read apart, with the servers that do not read as the file has them.
    struct Stored: Codable, Sendable {
        var list = MachineList()
        /// The file's object without its version.
        var object: [String: JSONValue]
        var unreadServers: [JSONValue] = []

        init(object: [String: JSONValue]) {
            self.object = object
        }

        init(from decoder: any Decoder) throws {
            let body = try Body(from: decoder)
            object = try [String: JSONValue](from: decoder)
            object["version"] = nil
            list = MachineList(client: body.client, servers: body.servers.compactMap(\.value))
            let entries = object["servers"]?.arrayValue ?? []
            unreadServers = zip(body.servers, entries).filter { $0.0.value == nil }.map(\.1)
        }

        func encode(to encoder: any Encoder) throws {
            try object.encode(to: encoder)
        }
    }

    /// The list of this layout, each server read apart.
    private struct Body: Decodable {
        var client: String
        var servers: [Lossy<SavedServer>]
    }
}
