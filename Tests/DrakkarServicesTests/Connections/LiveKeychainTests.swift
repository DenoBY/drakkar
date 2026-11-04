import Foundation
import Testing

@testable import DrakkarServices

/// The real Security calls on a throwaway service: the fakes can't tell what macOS answers.
///
/// Off unless asked: `DRAKKAR_LIVE_KEYCHAIN=1 swift test --filter LiveKeychainTests`. It writes to the login keychain
/// under its own service only and removes what it wrote.
@Suite(
    "Live Keychain",
    .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["DRAKKAR_LIVE_KEYCHAIN"] == "1")
)
struct LiveKeychainTests {
    private let keychain = SystemKeychain(
        service: "dev.drakkar.tests.live-keychain.\(UUID().uuidString.lowercased())",
        interaction: .refused
    )

    private func removeAll(_ accounts: [String]) async throws {
        for account in accounts { try await keychain.remove(account) }
    }

    @Test("accounts() lists what was stored, reading no value, and nothing once it is gone")
    func accounts() async throws {
        let names = ["logs/KEY", "logs/OTHER", "jira/KEY"]
        for name in names { try await keychain.store("value of \(name)", for: name) }
        do {
            #expect(try await Set(keychain.accounts()) == Set(names))
            #expect(try await keychain.contains("logs/KEY"))
            #expect(try await !keychain.contains("logs/NONE"))
        } catch {
            try await removeAll(names)
            throw error
        }
        try await removeAll(names)
        #expect(try await keychain.accounts().isEmpty)
    }

    @Test("A second store of an account replaces its value and leaves one item")
    func storeOverAnItem() async throws {
        let account = "logs/KEY"
        try await keychain.store("first", for: account)
        do {
            try await keychain.store("second", for: account)
            #expect(try await keychain.value(of: account) == "second")
            #expect(try await keychain.accounts() == [account])
        } catch {
            try await removeAll([account])
            throw error
        }
        try await removeAll([account])
        #expect(try await keychain.value(of: account) == nil)
    }

    @Test("Removing the values of connections no list names goes through the real calls")
    func leftValues() async throws {
        let names = ["gone/KEY", "kept/KEY"]
        for name in names { try await keychain.store("value", for: name) }
        do {
            let removed = try await ConnectionSecrets(keychain: keychain).removeValues(ofAllBut: ["kept"])
            #expect(removed == 1)
            #expect(try await keychain.accounts() == ["kept/KEY"])
        } catch {
            try await removeAll(names)
            throw error
        }
        try await removeAll(names)
    }
}
