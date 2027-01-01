package enum KeyAgreementUse: FixedLength { package static let byteCount = 32 }
package enum SigningUse: FixedLength { package static let byteCount = 32 }
package enum SignatureUse: FixedLength { package static let byteCount = 64 }

package typealias AgreementPublicKey = FixedBytes<KeyAgreementUse>
package typealias SigningPublicKey = FixedBytes<SigningUse>
package typealias Signature = FixedBytes<SignatureUse>

/// The use is a part of the type, so a key that signs is never taken for one that agrees on a secret.
package struct SecretKey<Use: Sendable>: Sendable {
    package let revealed: [UInt8]

    package init?(_ bytes: some Collection<UInt8>) {
        guard bytes.count == 32 else { return nil }
        revealed = Array(bytes)
    }

    init(leading bytes: some Collection<UInt8>) {
        precondition(bytes.count >= 32)
        revealed = Array(bytes.prefix(32))
    }
}

extension SecretKey: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    package var description: String { "<secret>" }
    package var debugDescription: String { "<secret>" }
    package var customMirror: Mirror { Mirror(self, children: []) }
}

package enum PreSharedUse: Sendable {}
package enum CipherUse: Sendable {}

package typealias AgreementKey = SecretKey<KeyAgreementUse>
package typealias SigningKey = SecretKey<SigningUse>
package typealias PreSharedKey = SecretKey<PreSharedUse>
package typealias CipherKey = SecretKey<CipherUse>

package struct LinkIdentity: Sendable {
    package let link: AgreementKey
    package let relay: SigningKey
    package let publicKeys: LinkPeer

    package init(
        link: AgreementKey,
        relay: SigningKey,
        cryptography: any LinkCryptography
    ) throws(CryptographyFailure) {
        self.link = link
        self.relay = relay
        publicKeys = LinkPeer(
            link: try cryptography.publicKey(of: link),
            relay: try cryptography.publicKey(of: relay)
        )
    }

    package static func new(_ cryptography: any LinkCryptography) throws(CryptographyFailure) -> Self {
        try LinkIdentity(
            link: cryptography.newAgreementKey(),
            relay: cryptography.newSigningKey(),
            cryptography: cryptography
        )
    }
}

package struct LinkPeer: Sendable, Hashable, Codable {
    package var link: AgreementPublicKey
    package var relay: SigningPublicKey

    package init(link: AgreementPublicKey, relay: SigningPublicKey) {
        self.link = link
        self.relay = relay
    }
}
