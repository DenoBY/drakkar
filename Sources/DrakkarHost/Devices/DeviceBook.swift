import DrakkarLink
import DrakkarLocalFiles
import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

struct DeviceBook: Codable, Sendable {
    struct Pair: Codable, Hashable, Sendable {
        let name: PlainLine
        let kind: DeviceKind
        let room: RoomNumber
        let keys: PairKeys
        let link: AgreementPublicKey
        let push: AgreementPublicKey
        let addedAt: Timestamp
        var lastSeen: Timestamp?
        /// Whether the relay had its room once: a room new to it later says that the relay lost its data.
        var hadRoom = false

        var device: HostEngine.DeviceID { HostEngine.DeviceID(rawValue: room.hex) }
    }

    struct Server: Codable, Hashable, Sendable {
        let id: String
        let name: PlainLine
        let link: AgreementPublicKey
        let relay: SigningPublicKey
    }

    struct Removed: Codable, Hashable, Sendable {
        let pair: Pair
        let at: Timestamp
        /// The Mac it was removed on: a copy of its list on another Mac finishes nothing for it.
        var machine: MachineFingerprint?
        var signature: Signature?
        let servers: [SigningPublicKey]
        var isRelayTold = false
        var areKeysLost = false
        var untold: [String]

        var waitsForRelay: Bool { !isRelayTold && !areKeysLost }
        var isFinished: Bool { !waitsForRelay && untold.isEmpty }
    }

    var isListLost = false
    var pairs: [Pair] = []
    var servers: [Server] = []
    var removed: [Removed] = []
}

struct DeviceBookFile: Sendable {
    static let name = "devices.json"

    let folder: URL?
    let log: DrakkarLog

    private enum Versions: Int, DataFileVersions {
        case v1 = 1

        static let kind = DataFileKind.userData

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1: nil
            }
        }
    }

    var stored: VersionedFile<DeviceBook>? {
        folder.map {
            VersionedFile(
                url: $0.appending(path: Self.name, directoryHint: .notDirectory),
                versions: Versions.self,
                mode: 0o600
            )
        }
    }

    func read() -> DeviceBook? {
        guard let stored else { return DeviceBook() }
        switch stored.read() {
        case .missing: return DeviceBook()
        case .content(let book, _): return book
        case .broken(let error):
            log.error("\(Self.name) not read", error: error)
            guard stored.setAside() != nil else { return nil }
            // At once: after a crash a missing file would say that there never was a device.
            let book = DeviceBook(isListLost: true)
            _ = write(book)
            return book
        case .newer(let version), .older(let version):
            log.error("\(Self.name) is of another version, left as it is", detail: "\(version)")
            return nil
        case .unreadable(let reason):
            log.error("\(Self.name) not read", detail: reason)
            return nil
        }
    }

    func write(_ book: DeviceBook) -> Bool {
        do {
            try stored?.write(book)
            return true
        } catch {
            log.error("\(Self.name) not written", error: error)
            return false
        }
    }
}
