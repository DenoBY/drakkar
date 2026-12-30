package struct PushSeal: Sendable {
    package static let overhead = KeyAgreementUse.byteCount + CipherState.tagBytes
    package static let mostBytes = PushBody.mostSealedBytes - overhead

    private static let version = 1

    private let prologue: [UInt8]
    private let cryptography: any LinkCryptography

    package init(room: RoomNumber, cryptography: any LinkCryptography = SwiftCryptography()) {
        prologue = Array("drakkar-link/\(Self.version)/push".utf8) + room.bytes
        self.cryptography = cryptography
    }

    package func seal(
        _ text: [UInt8],
        from machine: AgreementKey,
        to device: AgreementPublicKey
    ) throws(CryptographyFailure) -> [UInt8] {
        do {
            var state = try HandshakeState(
                .k,
                role: .initiator,
                prologue: prologue,
                key: machine,
                remoteKey: device,
                cryptography: cryptography
            )
            return try state.write(text)
        } catch {
            throw CryptographyFailure()
        }
    }

    package func open(
        _ sealed: [UInt8],
        from machine: AgreementPublicKey,
        with device: AgreementKey
    ) throws(CryptographyFailure) -> [UInt8] {
        do {
            var state = try HandshakeState(
                .k,
                role: .responder,
                prologue: prologue,
                key: device,
                remoteKey: machine,
                cryptography: cryptography
            )
            return try state.read(sealed)
        } catch {
            throw CryptographyFailure()
        }
    }
}
