import Darwin
import Foundation
import Security
import Synchronization

/// The direct Security calls, apart so tests never reach the user's real Keychain.
struct KeychainCalls: Sendable {
    var copy: @Sendable ([String: Any]) -> (status: OSStatus, result: CFTypeRef?)
    var add: @Sendable ([String: Any]) -> OSStatus
    var update: @Sendable ([String: Any], [String: Any]) -> OSStatus
    var delete: @Sendable ([String: Any]) -> OSStatus
    /// Turns Keychain's dialogs on or off for the whole process; `false` when it could not.
    var setInteractionAllowed: @Sendable (Bool) -> Bool

    static let system = KeychainCalls(
        copy: { query in
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            return (status, result)
        },
        add: { SecItemAdd($0 as CFDictionary, nil) },
        update: { SecItemUpdate($0 as CFDictionary, $1 as CFDictionary) },
        delete: { SecItemDelete($0 as CFDictionary) },
        setInteractionAllowed: setSystemInteractionAllowed
    )

    /// Calls `SecKeychainSetUserInteractionAllowed` by its symbol.
    ///
    /// It is deprecated, and warnings are errors here. Its replacement, `kSecUseAuthenticationContext` with
    /// `LAContext.interactionNotAllowed`, is not known to reach the dialog of a login keychain item, while this call
    /// does: an ad hoc signed copy gets `errSecAuthFailed` at once. A missing symbol makes the caller refuse the call.
    private static func setSystemInteractionAllowed(_ allowed: Bool) -> Bool {
        typealias Setter = @convention(c) (DarwinBoolean) -> OSStatus
        // RTLD_DEFAULT: Swift does not import that macro.
        let everyImage = UnsafeMutableRawPointer(bitPattern: -2)
        guard let symbol = dlsym(everyImage, "SecKeychainSetUserInteractionAllowed") else { return false }
        return unsafeBitCast(symbol, to: Setter.self)(DarwinBoolean(allowed)) == errSecSuccess
    }
}

/// Generic passwords of one service in the login keychain.
///
/// A program with the app's signature reads what the app saved without a dialog, from launchd and after a rebuild
/// too. With another signature, such as ad hoc, a read with ``KeychainInteraction/refused`` fails with a reason.
package struct SystemKeychain: KeychainStore {
    /// The queue of every call: the dialog switch is one per process, so a call that refuses
    /// dialogs must not overlap a call that allows them.
    private static let sharedQueue = DispatchQueue(label: "dev.drakkar.keychain", qos: .userInitiated)

    private let service: String
    /// What an item's label says before its account, as Keychain Access shows it.
    private let label: String
    private let interaction: KeychainInteraction
    /// How long a call that refuses dialogs may take; a call that allows them waits for the user.
    private let deadline: Duration
    private let calls: KeychainCalls
    private let queue: DispatchQueue

    /// Makes the store of this app's connections, named after the bundle id so a dev copy has its own items.
    ///
    /// - Parameter interaction: `.refused` for anything that can run with nobody at the Mac.
    /// - Returns: The store.
    package static func connections(interaction: KeychainInteraction) -> SystemKeychain {
        SystemKeychain(
            service: "\(Bundle.main.bundleIdentifier ?? "dev.drakkar").connections",
            interaction: interaction
        )
    }

    /// Makes the store of the passwords of this app's proxies for agents, named after the bundle id as
    /// ``connections(interaction:)``.
    ///
    /// - Parameter interaction: `.refused` for anything that can run with nobody at the Mac.
    /// - Returns: The store.
    package static func proxies(interaction: KeychainInteraction) -> SystemKeychain {
        SystemKeychain(
            service: "\(Bundle.main.bundleIdentifier ?? "dev.drakkar").proxy",
            label: "Drakkar proxy",
            interaction: interaction
        )
    }

    package static func devices(interaction: KeychainInteraction) -> SystemKeychain {
        SystemKeychain(
            service: "\(Bundle.main.bundleIdentifier ?? "dev.drakkar").devices",
            label: "Drakkar device",
            interaction: interaction
        )
    }

    init(
        service: String,
        label: String = "Drakkar connection",
        interaction: KeychainInteraction,
        deadline: Duration = .seconds(10),
        calls: KeychainCalls = .system,
        queue: DispatchQueue? = nil
    ) {
        self.service = service
        self.label = label
        self.interaction = interaction
        self.deadline = deadline
        self.calls = calls
        self.queue = queue ?? Self.sharedQueue
    }

    package func value(of account: String) async throws(KeychainError) -> String? {
        let base = itemQuery(account)
        let calls = calls
        let interaction = interaction
        return try await run { () throws(KeychainError) -> String? in
            var query = base.dictionary
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            let (status, result) = calls.copy(query)
            guard status != errSecItemNotFound else { return nil }
            guard status == errSecSuccess else { throw Self.error(for: status, interaction: interaction) }
            guard let data = result as? Data, let text = String(bytes: data, encoding: .utf8) else {
                throw .notText
            }
            return text
        }
    }

    package func contains(_ account: String) async throws(KeychainError) -> Bool {
        let base = itemQuery(account)
        let calls = calls
        let interaction = interaction
        return try await run { () throws(KeychainError) -> Bool in
            var query = base.dictionary
            query[kSecReturnAttributes as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            let status = calls.copy(query).status
            guard status != errSecItemNotFound else { return false }
            guard status == errSecSuccess else { throw Self.error(for: status, interaction: interaction) }
            return true
        }
    }

    package func store(_ value: String, for account: String) async throws(KeychainError) {
        let base = itemQuery(account)
        let data = Data(value.utf8)
        let calls = calls
        let interaction = interaction
        let label = "\(label) \(account)"
        try await run { () throws(KeychainError) in
            var item = base.dictionary
            item[kSecAttrLabel as String] = label
            item[kSecValueData as String] = data
            var status = calls.add(item)
            if status == errSecDuplicateItem {
                status = calls.update(base.dictionary, [kSecValueData as String: data])
            }
            // The item there belongs to a build signed otherwise, which alone may change it: it gives way to ours.
            if status == errSecInvalidOwnerEdit {
                let removed = calls.delete(base.dictionary)
                guard removed == errSecSuccess || removed == errSecItemNotFound else {
                    throw .heldByAnotherBuild(item: label)
                }
                status = calls.add(item)
            }
            guard status == errSecSuccess else { throw Self.error(for: status, interaction: interaction) }
        }
    }

    package func remove(_ account: String) async throws(KeychainError) {
        let base = itemQuery(account)
        let calls = calls
        let interaction = interaction
        let label = "\(label) \(account)"
        try await run { () throws(KeychainError) in
            let status = calls.delete(base.dictionary)
            if status == errSecInvalidOwnerEdit { throw .heldByAnotherBuild(item: label) }
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw Self.error(for: status, interaction: interaction)
            }
        }
    }

    package func accounts() async throws(KeychainError) -> [String] {
        let service = service
        let calls = calls
        let interaction = interaction
        return try await run { () throws(KeychainError) -> [String] in
            let (status, result) = calls.copy([
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecReturnAttributes as String: true,
                kSecMatchLimit as String: kSecMatchLimitAll,
            ])
            guard status != errSecItemNotFound else { return [] }
            guard status == errSecSuccess else { throw Self.error(for: status, interaction: interaction) }
            let items = result as? [[String: Any]] ?? []
            return items.compactMap { $0[kSecAttrAccount as String] as? String }
        }
    }

    package func refusingDialogs() -> any KeychainStore {
        SystemKeychain(
            service: service,
            label: label,
            interaction: .refused,
            deadline: deadline,
            calls: calls,
            queue: queue
        )
    }

    private func itemQuery(_ account: String) -> SendableQuery {
        SendableQuery(service: service, account: account)
    }

    /// The error for a status other than success and "not found".
    static func error(for status: OSStatus, interaction: KeychainInteraction) -> KeychainError {
        switch (status, interaction) {
        case (errSecInteractionNotAllowed, _), (errSecAuthFailed, .refused):
            .needsPermission
        case (errSecUserCanceled, _), (errSecAuthFailed, .allowed):
            .refusedByUser
        default:
            .failed(status: status, message: SecCopyErrorMessageString(status, nil) as String? ?? "unknown status")
        }
    }

    /// Runs a blocking Security call on the queue, with dialogs off when this store refuses them.
    ///
    /// The deadline holds even if the switch does not stop a dialog: the caller gets its failure and moves on, while
    /// the call stays on the queue until the dialog goes away.
    private func run<Output: Sendable>(
        _ call: @escaping @Sendable () throws(KeychainError) -> Output
    ) async throws(KeychainError) -> Output {
        let calls = calls
        let refusesDialogs = interaction == .refused
        let queue = queue
        let deadline = deadline
        typealias Answer = Result<Output, KeychainError>
        let result = await withCheckedContinuation { (continuation: CheckedContinuation<Answer, Never>) in
            let answer = FirstAnswer(continuation)
            queue.async {
                if refusesDialogs, !calls.setInteractionAllowed(false) {
                    answer.give(.failure(.cannotRefuseDialogs))
                    return
                }
                let outcome: Answer
                do throws(KeychainError) {
                    outcome = .success(try call())
                } catch {
                    outcome = .failure(error)
                }
                // Dialogs are back on before the caller hears the answer: what it does next, and the app's own calls,
                // find them as they were.
                if refusesDialogs { _ = calls.setInteractionAllowed(true) }
                answer.give(outcome)
            }
            if refusesDialogs {
                DispatchQueue.global().asyncAfter(deadline: .now() + deadline.timeInterval) {
                    answer.give(.failure(.noAnswer))
                }
            }
        }
        return try result.get()
    }
}

/// The attributes that name one item, in a form that can cross to the queue of the Security calls.
private struct SendableQuery: Sendable {
    let service: String
    let account: String

    var dictionary: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}

/// Resumes a continuation once, with whichever of the call and its deadline comes first.
private final class FirstAnswer<Output: Sendable>: Sendable {
    private let continuation: Mutex<CheckedContinuation<Result<Output, KeychainError>, Never>?>

    init(_ continuation: CheckedContinuation<Result<Output, KeychainError>, Never>) {
        self.continuation = Mutex(continuation)
    }

    func give(_ result: Result<Output, KeychainError>) {
        let waiting = continuation.withLock { value in
            defer { value = nil }
            return value
        }
        waiting?.resume(returning: result)
    }
}
