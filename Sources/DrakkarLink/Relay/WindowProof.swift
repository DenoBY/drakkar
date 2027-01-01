#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

package struct WindowProof: Sendable, Hashable {
    package let hostId: String
    package let run: UUID
    package let connection: UUID
    package let challenge: Challenge

    package init(hostId: String, run: UUID, connection: UUID, challenge: Challenge) {
        self.hostId = hostId
        self.run = run
        self.connection = connection
        self.challenge = challenge
    }

    package func signature(
        by owner: SigningKey,
        cryptography: any LinkCryptography
    ) throws(CryptographyFailure) -> Signature {
        try cryptography.sign(SignedStatement.windowProof(self, cryptography: cryptography), with: owner)
    }

    package func isGenuine(
        _ signature: Signature,
        by owner: SigningPublicKey,
        cryptography: any LinkCryptography
    ) -> Bool {
        cryptography.isValid(
            signature,
            of: SignedStatement.windowProof(self, cryptography: cryptography),
            by: owner
        )
    }
}
