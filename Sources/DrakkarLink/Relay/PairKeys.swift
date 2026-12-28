#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

package struct PairKeys: Sendable, Hashable, Codable {
    package let phone: SigningPublicKey
    package let mac: SigningPublicKey
    package let owner: SigningPublicKey

    package init(phone: SigningPublicKey, mac: SigningPublicKey, owner: SigningPublicKey) {
        self.phone = phone
        self.mac = mac
        self.owner = owner
    }

    package var areDistinct: Bool { Set([phone, mac, owner]).count == 3 }

    package func room(_ cryptography: any LinkCryptography) -> RoomNumber {
        RoomNumber(leading: cryptography.sha256(phone.bytes + mac.bytes + owner.bytes))
    }

    package func removal(
        by owner: SigningKey,
        cryptography: any LinkCryptography
    ) throws(CryptographyFailure) -> Signature {
        try cryptography.sign(SignedStatement.remove(self, room: room(cryptography)), with: owner)
    }
}

/// Each starts with a context of its own and has fields of a fixed length, so a signature of one never passes for
/// another.
enum SignedStatement {
    static func auth(
        address: String,
        room: RoomNumber,
        role: RelayRole,
        challenge: Challenge,
        cryptography: any LinkCryptography
    ) -> [UInt8] {
        Array("drakkar-relay-auth/1".utf8) + cryptography.sha256(Array(address.utf8)) + room.bytes
            + [role.signedByte] + challenge.bytes
    }

    static func remove(_ keys: PairKeys, room: RoomNumber) -> [UInt8] {
        Array("drakkar-pair-remove/1".utf8) + room.bytes + keys.phone.bytes + keys.mac.bytes + keys.owner.bytes
    }

    static func close(room: RoomNumber) -> [UInt8] {
        Array("drakkar-pair-close/1".utf8) + room.bytes
    }

    static func windowProof(_ proof: WindowProof, cryptography: any LinkCryptography) -> [UInt8] {
        Array("drakkar-window-proof/1".utf8) + cryptography.sha256(Array(proof.hostId.utf8)) + bytes(of: proof.run)
            + bytes(of: proof.connection) + proof.challenge.bytes
    }

    private static func bytes(of id: UUID) -> [UInt8] {
        withUnsafeBytes(of: id.uuid) { Array($0) }
    }
}

/// The relay may lie: delete nothing before ``isGenuine(room:phone:owner:cryptography:)``.
package struct PairClosure: Sendable, Hashable {
    package enum Way: String, Sendable, Hashable, Codable {
        case removed
        case left
    }

    package let way: Way
    package let signature: Signature
    package let keys: PairKeys

    package init(way: Way, signature: Signature, keys: PairKeys) {
        self.way = way
        self.signature = signature
        self.keys = keys
    }

    /// The Mac's key needs no comparing: the room's number holds it.
    package func isGenuine(
        room: RoomNumber,
        phone: SigningPublicKey,
        owner: SigningPublicKey,
        cryptography: any LinkCryptography
    ) -> Bool {
        guard keys.room(cryptography) == room, keys.phone == phone, keys.owner == owner else { return false }
        return switch way {
        case .removed:
            cryptography.isValid(signature, of: SignedStatement.remove(keys, room: room), by: owner)
        case .left:
            cryptography.isValid(signature, of: SignedStatement.close(room: room), by: phone)
        }
    }
}
