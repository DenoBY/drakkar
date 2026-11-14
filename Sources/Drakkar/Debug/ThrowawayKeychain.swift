#if DEBUG
import DrakkarServices

/// Values kept in memory for one run of a harness or a scenario: nothing reaches the user's Keychain.
actor ThrowawayKeychain: KeychainStore {
    private var items: [String: String] = [:]

    func value(of account: String) async throws(KeychainError) -> String? {
        items[account]
    }

    func contains(_ account: String) async throws(KeychainError) -> Bool {
        items[account] != nil
    }

    func store(_ value: String, for account: String) async throws(KeychainError) {
        items[account] = value
    }

    func remove(_ account: String) async throws(KeychainError) {
        items[account] = nil
    }

    func accounts() async throws(KeychainError) -> [String] {
        Array(items.keys)
    }
}
#endif
