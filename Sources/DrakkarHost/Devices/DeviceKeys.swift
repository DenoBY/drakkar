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

/// A hash: neither Keychain, nor the list of devices, nor the log needs the hardware's own number.
package struct MachineFingerprint: RawRepresentable, Codable, Hashable, Sendable {
    package let rawValue: String

    package init(rawValue: String) {
        self.rawValue = rawValue
    }

    package init(ofHardware id: String) {
        rawValue = SHA256Digest.hex(of: Data("drakkar-machine/1 \(id)".utf8))
    }
}

package typealias MachineFingerprintSource = @Sendable () throws(DeviceKeyFailure) -> MachineFingerprint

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

    struct Kept {
        let keys: DeviceKeys
        let machine: MachineFingerprint

        init?(_ text: SecretValue, cryptography: any LinkCryptography) {
            let parts = text.revealed.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 2, let keys = DeviceKeys(parts[0], cryptography: cryptography) else { return nil }
            self.keys = keys
            machine = MachineFingerprint(rawValue: parts[1])
        }
    }

    /// The three keys are one secret: a half of them would be of no use, and Keychain asks once.
    private init?(_ text: String, cryptography: any LinkCryptography) {
        guard let bytes = Data(base64Encoded: text).map(Array.init), bytes.count == 96,
            let link = AgreementKey(bytes[0..<32]), let relay = SigningKey(bytes[32..<64]),
            let owner = SigningKey(bytes[64..<96]),
            let identity = try? LinkIdentity(link: link, relay: relay, cryptography: cryptography)
        else { return nil }
        try? self.init(identity: identity, owner: owner, cryptography: cryptography)
    }

    func text(boundTo machine: MachineFingerprint) -> SecretValue {
        let keys = Data(identity.link.revealed + identity.relay.revealed + owner.revealed).base64EncodedString()
        return SecretValue("\(keys).\(machine.rawValue)")
    }

    func pair(with phone: SigningPublicKey) -> PairKeys {
        PairKeys(phone: phone, mac: identity.publicKeys.relay, owner: ownerPublic)
    }
}

actor DeviceKeyring {
    struct Found: Sendable {
        /// `nil` too for keys that came here with a copy of another Mac: two with the same push each other out.
        let keys: DeviceKeys?
        let machine: MachineFingerprint
    }

    private let store: any DeviceKeyStore
    private let machine: MachineFingerprintSource
    private let cryptography: any LinkCryptography
    /// One at a time: two that find no keys would both make some, and the pairs of the first be lost.
    private let order = HookOrder()

    init(_ store: any DeviceKeyStore, machine: @escaping MachineFingerprintSource, cryptography: any LinkCryptography) {
        self.store = store
        self.machine = machine
        self.cryptography = cryptography
    }

    func read(mayAsk: Bool) async throws(DeviceKeyFailure) -> Found {
        try await inOrder { () throws(DeviceKeyFailure) in try await self.find(mayAsk: mayAsk) }
    }

    func readOrMake() async throws(DeviceKeyFailure) -> Found {
        try await inOrder { () throws(DeviceKeyFailure) in
            let found = try await self.find(mayAsk: true)
            guard found.keys == nil else { return found }
            guard
                let keys = try? DeviceKeys(
                    identity: .new(self.cryptography),
                    owner: self.cryptography.newSigningKey(),
                    cryptography: self.cryptography
                )
            else { throw DeviceKeyFailure(sentence: "The keys could not be made.") }
            try await self.store.keep(keys.text(boundTo: found.machine))
            return Found(keys: keys, machine: found.machine)
        }
    }

    private func find(mayAsk: Bool) async throws(DeviceKeyFailure) -> Found {
        let machine = try machine()
        guard let text = try await store.keys(mayAsk: mayAsk) else { return Found(keys: nil, machine: machine) }
        guard let kept = DeviceKeys.Kept(text, cryptography: cryptography) else {
            throw DeviceKeyFailure(sentence: "The keys for devices do not read.")
        }
        return Found(keys: kept.machine == machine ? kept.keys : nil, machine: machine)
    }

    private func inOrder<Value: Sendable>(
        _ work: @escaping @Sendable () async throws(DeviceKeyFailure) -> Value
    ) async throws(DeviceKeyFailure) -> Value {
        try await order.enqueue { () async -> Result<Value, DeviceKeyFailure> in
            do throws(DeviceKeyFailure) { return .success(try await work()) } catch { return .failure(error) }
        }.value(or: .failure(DeviceKeyFailure(sentence: "Drakkar is quitting."))).get()
    }
}
