import Synchronization

@testable import DrakkarLink

final class TestCryptography: LinkCryptography {
    private let real = SwiftCryptography()
    private let ephemerals: Mutex<[AgreementKey]>
    private let sharedSecret: [UInt8]?
    private let agreed = Atomic(0)

    var agreementCount: Int { agreed.load(ordering: .relaxed) }

    init(ephemerals: [AgreementKey] = [], sharedSecret: [UInt8]? = nil) {
        self.ephemerals = Mutex(ephemerals)
        self.sharedSecret = sharedSecret
    }

    func newAgreementKey() -> AgreementKey {
        ephemerals.withLock { $0.isEmpty ? nil : $0.removeFirst() } ?? real.newAgreementKey()
    }

    func x25519(_ key: AgreementKey, _ other: AgreementPublicKey) throws(CryptographyFailure) -> [UInt8] {
        agreed.add(1, ordering: .relaxed)
        if let sharedSecret { return sharedSecret }
        return try real.x25519(key, other)
    }

    func randomBytes(_ count: Int) -> [UInt8] { real.randomBytes(count) }
    func publicKey(of key: AgreementKey) throws(CryptographyFailure) -> AgreementPublicKey {
        try real.publicKey(of: key)
    }
    func newSigningKey() -> SigningKey { real.newSigningKey() }
    func publicKey(of key: SigningKey) throws(CryptographyFailure) -> SigningPublicKey {
        try real.publicKey(of: key)
    }
    func sign(_ message: [UInt8], with key: SigningKey) throws(CryptographyFailure) -> Signature {
        try real.sign(message, with: key)
    }
    func isValid(_ signature: Signature, of message: [UInt8], by key: SigningPublicKey) -> Bool {
        real.isValid(signature, of: message, by: key)
    }
    func sha256(_ bytes: [UInt8]) -> [UInt8] { real.sha256(bytes) }
    func hkdf(salt: [UInt8], secret: [UInt8], byteCount: Int) -> [UInt8] {
        real.hkdf(salt: salt, secret: secret, byteCount: byteCount)
    }
    func seal(
        _ bytes: [UInt8],
        key: CipherKey,
        nonce: [UInt8],
        authenticating: [UInt8]
    ) throws(CryptographyFailure) -> [UInt8] {
        try real.seal(bytes, key: key, nonce: nonce, authenticating: authenticating)
    }
    func open(
        _ sealed: ArraySlice<UInt8>,
        key: CipherKey,
        nonce: [UInt8],
        authenticating: [UInt8]
    ) throws(CryptographyFailure) -> [UInt8] {
        try real.open(sealed, key: key, nonce: nonce, authenticating: authenticating)
    }
}
