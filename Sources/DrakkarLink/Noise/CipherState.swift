struct CipherState: Sendable {
    static let tagBytes = 16

    private let cryptography: any LinkCryptography
    private var key: CipherKey?
    private var nonce: UInt64

    init(key: CipherKey?, nonce: UInt64 = 0, cryptography: any LinkCryptography) {
        self.key = key
        self.nonce = nonce
        self.cryptography = cryptography
    }

    mutating func encrypt(_ text: [UInt8], authenticating: [UInt8] = []) throws(NoiseError) -> [UInt8] {
        let key = try takeKey()
        guard text.count + Self.tagBytes <= noiseMessageLimit else { throw .tooLong }
        let sealed: [UInt8]
        do {
            sealed = try cryptography.seal(text, key: key, nonce: nonceBytes, authenticating: authenticating)
        } catch {
            throw .badKey
        }
        advance(key)
        return sealed
    }

    mutating func decrypt(
        _ sealed: ArraySlice<UInt8>,
        authenticating: [UInt8] = []
    ) throws(NoiseError) -> [UInt8] {
        let key = try takeKey()
        guard sealed.count <= noiseMessageLimit else { throw .tooLong }
        guard sealed.count >= Self.tagBytes else { throw .tooShort }
        let text: [UInt8]
        do {
            text = try cryptography.open(sealed, key: key, nonce: nonceBytes, authenticating: authenticating)
        } catch {
            throw .notAuthentic
        }
        advance(key)
        return text
    }

    /// The key is gone from the state until the message is through: whatever fails in between leaves the state dead.
    private mutating func takeKey() throws(NoiseError) -> CipherKey {
        guard let key = key.take() else { throw .dead }
        // Noise reserves the last nonce for rekeying.
        guard nonce < .max else { throw .exhausted }
        return key
    }

    private mutating func advance(_ key: CipherKey) {
        self.key = key
        nonce += 1
    }

    private var nonceBytes: [UInt8] {
        [0, 0, 0, 0] + (0..<8).map { UInt8(truncatingIfNeeded: nonce >> ($0 * 8)) }
    }
}
