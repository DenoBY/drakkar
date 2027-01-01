import DrakkarModel

package enum CollapseUse: FixedLength { package static let byteCount = 16 }

package typealias CollapseID = FixedBytes<CollapseUse>

extension CollapseID {
    static let none = CollapseID(leading: Array(repeating: 0, count: CollapseUse.byteCount))

    /// Hashes the host in because a key such as `machine:…` is easy to guess.
    package init(of key: String, host: HostID, cryptography: any LinkCryptography) {
        let hostHash = cryptography.sha256(Array(host.rawValue.utf8))
        self.init(leading: cryptography.sha256(Array("drakkar-push/1".utf8) + hostHash + Array(key.utf8)))
    }
}

package struct PushBody: Sendable, Hashable {
    package enum Act: Sendable, Hashable {
        /// `lifetime` is how long Apple keeps it for a device that is away, in whole seconds.
        case show(lifetime: Duration, collapse: CollapseID)
        case withdraw
    }

    static let version: UInt8 = 1
    static let headerBytes = 22
    /// What fits Apple's 4096 bytes in base64, with the relay's JSON around it.
    package static let mostSealedBytes = 2800

    package let act: Act
    package let sealed: [UInt8]

    package init?(_ act: Act, sealed: [UInt8]) {
        guard sealed.count <= Self.mostSealedBytes else { return nil }
        self.act = act
        self.sealed = sealed
    }

    package init?(_ bytes: [UInt8]) {
        guard bytes.count >= Self.headerBytes, bytes[0] == Self.version,
            let collapse = CollapseID(bytes[6..<Self.headerBytes])
        else { return nil }
        let seconds = bytes[2..<6].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        let act: Act
        switch bytes[1] {
        case 0: act = .show(lifetime: .seconds(Int64(seconds)), collapse: collapse)
        case 1: act = .withdraw
        default: return nil
        }
        self.init(act, sealed: Array(bytes[Self.headerBytes...]))
    }

    package var bytes: [UInt8] {
        switch act {
        case .show(let lifetime, let collapse): header(0, lifetime, collapse) + sealed
        case .withdraw: header(1, .zero, .none) + sealed
        }
    }

    private func header(_ act: UInt8, _ lifetime: Duration, _ collapse: CollapseID) -> [UInt8] {
        let seconds = UInt32(clamping: lifetime.components.seconds)
        return [Self.version, act] + (0..<4).map { UInt8(truncatingIfNeeded: seconds >> (24 - $0 * 8)) }
            + collapse.bytes
    }
}
