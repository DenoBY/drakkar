package protocol LinkCryptography: Sendable {
    func randomBytes(_ count: Int) -> [UInt8]

    func newAgreementKey() -> AgreementKey
    func publicKey(of key: AgreementKey) throws(CryptographyFailure) -> AgreementPublicKey
    /// All zeros included: ``sharedSecret(_:with:)`` is what refuses those.
    func x25519(_ key: AgreementKey, _ other: AgreementPublicKey) throws(CryptographyFailure) -> [UInt8]

    func newSigningKey() -> SigningKey
    func publicKey(of key: SigningKey) throws(CryptographyFailure) -> SigningPublicKey
    func sign(_ message: [UInt8], with key: SigningKey) throws(CryptographyFailure) -> Signature
    func isValid(_ signature: Signature, of message: [UInt8], by key: SigningPublicKey) -> Bool

    func sha256(_ bytes: [UInt8]) -> [UInt8]
    /// RFC 5869 with an empty `info`.
    func hkdf(salt: [UInt8], secret: [UInt8], byteCount: Int) -> [UInt8]

    func seal(
        _ bytes: [UInt8],
        key: CipherKey,
        nonce: [UInt8],
        authenticating: [UInt8]
    ) throws(CryptographyFailure) -> [UInt8]
    func open(
        _ sealed: ArraySlice<UInt8>,
        key: CipherKey,
        nonce: [UInt8],
        authenticating: [UInt8]
    ) throws(CryptographyFailure) -> [UInt8]
}

package struct CryptographyFailure: Error, Hashable, Sendable {
    package init() {}
}

extension LinkCryptography {
    /// Refuses an all-zero secret, whatever the library does: the other key is then a point of low order, and anybody
    /// knows the secret.
    func sharedSecret(
        _ key: AgreementKey,
        with other: AgreementPublicKey
    ) throws(CryptographyFailure) -> [UInt8] {
        let secret = try x25519(key, other)
        guard secret.reduce(0, |) != 0 else { throw CryptographyFailure() }
        return secret
    }
}
