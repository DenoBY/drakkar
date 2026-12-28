import Crypto

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

package struct SwiftCryptography: LinkCryptography {
    package init() {}

    package func randomBytes(_ count: Int) -> [UInt8] {
        SymmetricKey(size: SymmetricKeySize(bitCount: count * 8)).withUnsafeBytes { Array($0) }
    }

    package func newAgreementKey() -> AgreementKey {
        AgreementKey(leading: Curve25519.KeyAgreement.PrivateKey().rawRepresentation)
    }

    package func publicKey(of key: AgreementKey) throws(CryptographyFailure) -> AgreementPublicKey {
        try attempt { AgreementPublicKey(leading: Array(try agreement(key).publicKey.rawRepresentation)) }
    }

    package func x25519(_ key: AgreementKey, _ other: AgreementPublicKey) throws(CryptographyFailure) -> [UInt8] {
        try attempt {
            let other = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: other.bytes)
            return try agreement(key).sharedSecretFromKeyAgreement(with: other).withUnsafeBytes { Array($0) }
        }
    }

    package func newSigningKey() -> SigningKey {
        SigningKey(leading: Curve25519.Signing.PrivateKey().rawRepresentation)
    }

    package func publicKey(of key: SigningKey) throws(CryptographyFailure) -> SigningPublicKey {
        try attempt { SigningPublicKey(leading: Array(try signing(key).publicKey.rawRepresentation)) }
    }

    package func sign(_ message: [UInt8], with key: SigningKey) throws(CryptographyFailure) -> Signature {
        try attempt { Signature(leading: Array(try signing(key).signature(for: message))) }
    }

    package func isValid(_ signature: Signature, of message: [UInt8], by key: SigningPublicKey) -> Bool {
        guard let key = try? Curve25519.Signing.PublicKey(rawRepresentation: key.bytes) else { return false }
        return key.isValidSignature(signature.bytes, for: message)
    }

    package func sha256(_ bytes: [UInt8]) -> [UInt8] {
        Array(SHA256.hash(data: bytes))
    }

    package func hkdf(salt: [UInt8], secret: [UInt8], byteCount: Int) -> [UInt8] {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: secret),
            salt: salt,
            outputByteCount: byteCount
        ).withUnsafeBytes { Array($0) }
    }

    package func seal(
        _ bytes: [UInt8],
        key: CipherKey,
        nonce: [UInt8],
        authenticating: [UInt8]
    ) throws(CryptographyFailure) -> [UInt8] {
        try attempt {
            let box = try ChaChaPoly.seal(
                bytes,
                using: SymmetricKey(data: key.revealed),
                nonce: ChaChaPoly.Nonce(data: nonce),
                authenticating: authenticating
            )
            return Array(box.ciphertext) + Array(box.tag)
        }
    }

    package func open(
        _ sealed: ArraySlice<UInt8>,
        key: CipherKey,
        nonce: [UInt8],
        authenticating: [UInt8]
    ) throws(CryptographyFailure) -> [UInt8] {
        try attempt {
            let box = try ChaChaPoly.SealedBox(
                nonce: ChaChaPoly.Nonce(data: nonce),
                ciphertext: sealed.dropLast(16),
                tag: sealed.suffix(16)
            )
            return Array(
                try ChaChaPoly.open(box, using: SymmetricKey(data: key.revealed), authenticating: authenticating)
            )
        }
    }

    private func agreement(_ key: AgreementKey) throws -> Curve25519.KeyAgreement.PrivateKey {
        try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: key.revealed)
    }

    private func signing(_ key: SigningKey) throws -> Curve25519.Signing.PrivateKey {
        try Curve25519.Signing.PrivateKey(rawRepresentation: key.revealed)
    }

    private func attempt<Value>(_ work: () throws -> Value) throws(CryptographyFailure) -> Value {
        do { return try work() } catch { throw CryptographyFailure() }
    }
}
