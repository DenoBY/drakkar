import DrakkarHost
import DrakkarModel
import DrakkarServices
import Testing

@testable import Drakkar

@Suite struct MacDeviceKeysTests {
    private actor Keychain: KeychainStore {
        private(set) var items: [String: String] = [:]
        private let refusal: KeychainError?

        init(refusing refusal: KeychainError? = nil) {
            self.refusal = refusal
        }

        func value(of account: String) async throws(KeychainError) -> String? {
            if let refusal { throw refusal }
            return items[account]
        }

        func contains(_ account: String) async throws(KeychainError) -> Bool { items[account] != nil }
        func store(_ value: String, for account: String) async throws(KeychainError) {
            if let refusal { throw refusal }
            items[account] = value
        }
        func remove(_ account: String) async throws(KeychainError) { items[account] = nil }
        func accounts() async throws(KeychainError) -> [String] { Array(items.keys) }
        nonisolated func refusingDialogs() -> any KeychainStore { Keychain(refusing: .needsPermission) }
    }

    @Test func keysAreOneItemReadWithADialogOnlyWhenTheUserIsThere() async throws {
        let keychain = Keychain()
        let keys = MacDeviceKeys(keychain: keychain)
        #expect(try await keys.keys(mayAsk: true) == nil)
        try await keys.keep(SecretValue("secret"))
        #expect(await keychain.items == ["keys": "secret"])
        #expect(try await keys.keys(mayAsk: true)?.revealed == "secret")
        await #expect(throws: DeviceKeyFailure(sentence: KeychainError.needsPermission.description)) {
            _ = try await keys.keys(mayAsk: false)
        }
    }

    @Test func refusalIsToldInTheWordsOfKeychain() async throws {
        let keys = MacDeviceKeys(keychain: Keychain(refusing: .refusedByUser))
        await #expect(throws: DeviceKeyFailure(sentence: KeychainError.refusedByUser.description)) {
            try await keys.keep(SecretValue("secret"))
        }
    }
}
