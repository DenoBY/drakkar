import DrakkarLink
import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

package struct DeviceKeyFailure: Error, Sendable, Hashable, UserFacingError {
    package let sentence: String

    package init(sentence: String) {
        self.sentence = sentence
    }
}

package protocol DeviceKeyStore: Sendable {
    /// `mayAsk` says that the user is there to answer a dialog; without it none may show.
    func keys(mayAsk: Bool) async throws(DeviceKeyFailure) -> SecretValue?
    func keep(_ keys: SecretValue) async throws(DeviceKeyFailure)
}

struct DeviceKeys: Sendable {
    let identity: LinkIdentity
    let owner: SigningKey
    let ownerPublic: SigningPublicKey

    init(identity: LinkIdentity, owner: SigningKey, cryptography: any LinkCryptography) throws(CryptographyFailure) {
        self.identity = identity
        self.owner = owner
        ownerPublic = try cryptography.publicKey(of: owner)
    }

    /// The three keys are one secret: a half of them would be of no use, and Keychain asks once.
    init?(_ text: SecretValue, cryptography: any LinkCryptography) {
        guard let bytes = Data(base64Encoded: text.revealed).map(Array.init), bytes.count == 96,
            let link = AgreementKey(bytes[0..<32]), let relay = SigningKey(bytes[32..<64]),
            let owner = SigningKey(bytes[64..<96]),
            let identity = try? LinkIdentity(link: link, relay: relay, cryptography: cryptography)
        else { return nil }
        try? self.init(identity: identity, owner: owner, cryptography: cryptography)
    }

    var text: SecretValue {
        SecretValue(Data(identity.link.revealed + identity.relay.revealed + owner.revealed).base64EncodedString())
    }

    func pair(with phone: SigningPublicKey) -> PairKeys {
        PairKeys(phone: phone, mac: identity.publicKeys.relay, owner: ownerPublic)
    }
}

actor DeviceKeyring {
    private let store: any DeviceKeyStore
    private let cryptography: any LinkCryptography
    /// One at a time: two that find no keys would both make some, and the pairs of the first be lost.
    private let order = HookOrder()

    init(_ store: any DeviceKeyStore, cryptography: any LinkCryptography) {
        self.store = store
        self.cryptography = cryptography
    }

    func read(mayAsk: Bool) async throws(DeviceKeyFailure) -> DeviceKeys? {
        try await inOrder { () throws(DeviceKeyFailure) in try await self.find(mayAsk: mayAsk) }
    }

    func readOrMake() async throws(DeviceKeyFailure) -> DeviceKeys {
        try await inOrder { () throws(DeviceKeyFailure) in
            if let keys = try await self.find(mayAsk: true) { return keys }
            guard
                let keys = try? DeviceKeys(
                    identity: .new(self.cryptography),
                    owner: self.cryptography.newSigningKey(),
                    cryptography: self.cryptography
                )
            else { throw DeviceKeyFailure(sentence: "The keys could not be made.") }
            try await self.store.keep(keys.text)
            return keys
        }
    }

    private func find(mayAsk: Bool) async throws(DeviceKeyFailure) -> DeviceKeys? {
        guard let text = try await store.keys(mayAsk: mayAsk) else { return nil }
        guard let keys = DeviceKeys(text, cryptography: cryptography) else {
            throw DeviceKeyFailure(sentence: "The keys for devices do not read.")
        }
        return keys
    }

    private func inOrder<Value: Sendable>(
        _ work: @escaping @Sendable () async throws(DeviceKeyFailure) -> Value
    ) async throws(DeviceKeyFailure) -> Value {
        try await order.enqueue { () async -> Result<Value, DeviceKeyFailure> in
            do throws(DeviceKeyFailure) { return .success(try await work()) } catch { return .failure(error) }
        }.value(or: .failure(DeviceKeyFailure(sentence: "Drakkar is quitting."))).get()
    }
}
