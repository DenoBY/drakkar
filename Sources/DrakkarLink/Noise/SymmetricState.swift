struct SymmetricState: Sendable {
    private let cryptography: any LinkCryptography
    private var chainingKey: CipherKey
    private(set) var hash: [UInt8]
    private var cipher: CipherState?

    init(protocolName: String, cryptography: any LinkCryptography) {
        self.cryptography = cryptography
        let name = Array(protocolName.utf8)
        hash = name.count <= 32 ? name + Array(repeating: 0, count: 32 - name.count) : cryptography.sha256(name)
        chainingKey = CipherKey(leading: hash)
    }

    var overhead: Int { cipher == nil ? 0 : CipherState.tagBytes }

    mutating func mixHash(_ bytes: some Collection<UInt8>) {
        hash = cryptography.sha256(hash + bytes)
    }

    mutating func mixKey(_ secret: [UInt8]) {
        let keys = derive(from: secret, count: 2)
        chainingKey = keys[0]
        cipher = CipherState(key: keys[1], cryptography: cryptography)
    }

    mutating func mixKeyAndHash(_ secret: [UInt8]) {
        let keys = derive(from: secret, count: 3)
        chainingKey = keys[0]
        mixHash(keys[1].revealed)
        cipher = CipherState(key: keys[2], cryptography: cryptography)
    }

    mutating func encryptAndHash(_ text: [UInt8]) throws(NoiseError) -> [UInt8] {
        let sealed = try cipher?.encrypt(text, authenticating: hash) ?? text
        mixHash(sealed)
        return sealed
    }

    mutating func decryptAndHash(_ sealed: ArraySlice<UInt8>) throws(NoiseError) -> [UInt8] {
        let text = try cipher?.decrypt(sealed, authenticating: hash) ?? Array(sealed)
        mixHash(sealed)
        return text
    }

    func split() -> (initiator: CipherState, responder: CipherState) {
        let keys = derive(from: [], count: 2)
        return (
            CipherState(key: keys[0], cryptography: cryptography),
            CipherState(key: keys[1], cryptography: cryptography)
        )
    }

    /// Noise's HKDF is RFC 5869's with the chaining key as the salt and no `info`.
    private func derive(from secret: [UInt8], count: Int) -> [CipherKey] {
        let bytes = cryptography.hkdf(salt: chainingKey.revealed, secret: secret, byteCount: count * 32)
        return (0..<count).map { CipherKey(leading: bytes.dropFirst($0 * 32)) }
    }
}
