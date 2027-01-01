import DrakkarLink
import DrakkarLocalFiles
import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

struct TrustedMac: Codable, Sendable, Hashable {
    struct Device: Codable, Sendable, Hashable {
        let name: PlainLine
        let link: AgreementPublicKey
        let relay: SigningPublicKey
        let push: AgreementPublicKey
        let mac: SigningPublicKey
    }

    let owner: SigningPublicKey
    var devices: [Device] = []

    func keys(of device: Device) -> PairKeys {
        PairKeys(phone: device.relay, mac: device.mac, owner: owner)
    }
}

/// In a folder of this machine alone: two servers of one home with the same keys would push each other out of the relay.
package struct ServerDeviceFiles: Sendable {
    package enum Failure: Error, Sendable, Hashable, UserFacingError {
        case unreadable(String, reason: String)
        case broken(String)
        case notWritten(String, reason: String)
        case busy

        package var sentence: String {
            switch self {
            case .unreadable(let file, let reason): "\(file) can't be read: \(reason)"
            case .broken(let file): "\(file) does not read."
            case .notWritten(let file, let reason): "\(file) can't be written: \(reason)"
            case .busy: "The list of devices can't be held."
            }
        }
    }

    struct Macs: Codable, Sendable {
        var macs: [TrustedMac] = []
    }

    struct Keys: Codable, Sendable {
        let keys: String
    }

    private enum MacVersions: Int, DataFileVersions {
        case v1 = 1

        static let kind = DataFileKind.userData

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1: nil
            }
        }
    }

    private enum KeyVersions: Int, DataFileVersions {
        case v1 = 1

        static let kind = DataFileKind.userData

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1: nil
            }
        }
    }

    static let macsName = "trusted-macs.json"
    static let keysName = "device-keys.json"
    private static let lockWait: Duration = .seconds(10)

    let folder: URL
    private let cryptography = SwiftCryptography()

    package init(folder: URL) {
        self.folder = folder
    }

    var macsFile: VersionedFile<Macs> {
        VersionedFile(url: file(Self.macsName), versions: MacVersions.self, mode: 0o600)
    }

    var keysFile: VersionedFile<Keys> {
        VersionedFile(url: file(Self.keysName), versions: KeyVersions.self, mode: 0o600)
    }

    private func file(_ name: String) -> URL {
        folder.appending(path: name, directoryHint: .notDirectory)
    }

    func macs() throws(Failure) -> [TrustedMac] {
        try content(of: macsFile)?.macs ?? []
    }

    func identity() throws(Failure) -> LinkIdentity? {
        guard let text = try content(of: keysFile)?.keys else { return nil }
        guard let bytes = Data(base64Encoded: text).map(Array.init), bytes.count == 64,
            let link = AgreementKey(bytes[0..<32]), let relay = SigningKey(bytes[32..<64]),
            let identity = try? LinkIdentity(link: link, relay: relay, cryptography: cryptography)
        else { throw .broken(Self.keysName) }
        return identity
    }

    private func content<Content>(of file: VersionedFile<Content>) throws(Failure) -> Content? {
        let name = file.url.lastPathComponent
        guard let data = try Self.ownBytes(of: file.url) else { return nil }
        switch file.decode(data) {
        case .content(let content, _): return content
        case .missing: return nil
        case .broken: throw .broken(name)
        case .unreadable(let reason): throw .unreadable(name, reason: reason)
        case .newer(let version), .older(let version): throw .unreadable(name, reason: "it is of version \(version)")
        }
    }

    private func settleOlder<Content>(
        _ file: VersionedFile<Content>,
        under _: borrowing Lock
    ) throws(Failure) {
        guard let data = try Self.ownBytes(of: file.url) else { return }
        _ = file.settlingOlder(file.decode(data))
    }

    private static func ownBytes(of file: URL) throws(Failure) -> Data? {
        let name = file.lastPathComponent
        func failure(_ reason: String) -> Failure { .unreadable(name, reason: reason) }
        let descriptor = open(
            file.path(percentEncoded: false),
            O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC
        )
        guard descriptor >= 0 else {
            if errno == ENOENT { return nil }
            throw failure(errno == ELOOP ? "it is a link" : ErrorText.of(errno: errno))
        }
        defer { close(descriptor) }
        var status = stat()
        guard fstat(descriptor, &status) == 0 else { throw failure(ErrorText.of(errno: errno)) }
        guard status.st_mode & S_IFMT == S_IFREG else { throw failure("it is not a file") }
        guard status.st_uid == geteuid() else { throw failure("it is another user's") }
        guard status.st_mode & 0o077 == 0 else { throw failure("others can open it") }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1 << 16)
        while true {
            let count = read(descriptor, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else { throw failure(ErrorText.of(errno: errno)) }
            guard count > 0 else { return data }
            data.append(contentsOf: buffer[..<count])
        }
    }

    struct Lock: ~Copyable {
        fileprivate let descriptor: Int32

        deinit {
            close(descriptor)
        }
    }

    func lock() async throws(Failure) -> Lock {
        let file = file("lock")
        let descriptor = open(
            file.path(percentEncoded: false),
            O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC,
            0o600
        )
        guard descriptor >= 0 else {
            throw .notWritten(file.lastPathComponent, reason: ErrorText.of(errno: errno))
        }
        let lock = Lock(descriptor: descriptor)
        let deadline = ContinuousClock.now + Self.lockWait
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            guard ContinuousClock.now < deadline, (try? await Task.sleep(for: .milliseconds(20))) != nil else {
                throw .busy
            }
        }
        return lock
    }

    func write(_ macs: [TrustedMac], under _: borrowing Lock) throws(Failure) {
        do {
            try macsFile.write(Macs(macs: macs))
        } catch {
            throw .notWritten(Self.macsName, reason: ErrorText.of(error))
        }
    }

    /// Keys that do not read are never replaced: the server would turn into another one for every device.
    package func trust(_ owner: SigningPublicKey) async throws(Failure) -> LinkPeer {
        let lock = try await lock()
        try settleOlder(keysFile, under: lock)
        try settleOlder(macsFile, under: lock)
        let kept = try identity()
        let identity = if let kept { kept } else { try newIdentity() }
        var macs: [TrustedMac]
        do throws(Failure) {
            macs = try self.macs()
        } catch {
            guard case .broken = error, macsFile.setAside() != nil else { throw error }
            macs = []
        }
        if !macs.contains(where: { $0.owner == owner }) {
            macs.append(TrustedMac(owner: owner))
            try write(macs, under: lock)
        }
        return identity.publicKeys
    }

    package func forget(_ owner: SigningPublicKey) async throws(Failure) {
        let lock = try await lock()
        try settleOlder(macsFile, under: lock)
        let macs = try macs()
        guard macs.contains(where: { $0.owner == owner }) else { return }
        try write(macs.filter { $0.owner != owner }, under: lock)
    }

    private func newIdentity() throws(Failure) -> LinkIdentity {
        do {
            let identity = try LinkIdentity.new(cryptography)
            let text = Data(identity.link.revealed + identity.relay.revealed).base64EncodedString()
            let data = try keysFile.encode(Keys(keys: text))
            try AtomicFile.write(data, to: keysFile.url, mode: 0o600, exclusive: true)
            return identity
        } catch {
            throw .notWritten(Self.keysName, reason: ErrorText.of(error))
        }
    }
}
