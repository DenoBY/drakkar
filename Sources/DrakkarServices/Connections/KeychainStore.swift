import DrakkarModel
import Foundation

/// Whether Keychain may show a dialog for a call.
package enum KeychainInteraction: Sendable, Hashable {
    /// The user is at the app and can answer it.
    case allowed
    /// Nobody may be there, as in a background run: a call that would ask fails with a reason instead.
    case refused
}

/// Why Keychain gave no answer, in words for the person who can fix it.
package enum KeychainError: Error, Sendable, Hashable, UserFacingError, CustomStringConvertible {
    /// Reading would need a dialog, and this caller must not show one.
    case needsPermission
    /// The dialog was answered with no.
    case refusedByUser
    /// The call did not come back in time, so it may be waiting on a dialog nobody sees.
    case noAnswer
    /// This macOS no longer lets a caller turn dialogs off, so the call was not made.
    case cannotRefuseDialogs
    /// The item is not text.
    case notText
    /// An item of that name was saved by a build of Drakkar signed otherwise, and Keychain lets neither this build
    /// change it nor delete it; `item` is its name in Keychain Access.
    case heldByAnotherBuild(item: String)
    /// Any other status, with the system's own words for it.
    case failed(status: Int32, message: String)

    package var description: String {
        switch self {
        case .needsPermission:
            "Keychain would have to ask, and nobody can answer in the background. This copy of Drakkar may be "
                + "signed differently from the one that saved the secret: open Drakkar and set the secret again."
        case .refusedByUser:
            "Keychain access was refused. Try again and allow it."
        case .noAnswer:
            "Keychain did not answer in time. Open Drakkar and set the secret again."
        case .cannotRefuseDialogs:
            "This version of macOS can't read Keychain without risking a dialog. Run it from Drakkar's window."
        case .notText:
            "The value in Keychain is not text. Set the secret again."
        case .heldByAnotherBuild(let item):
            "Keychain already holds \(item) from another build of Drakkar: delete it in Keychain Access."
        case .failed(let status, let message):
            "Keychain failed (\(status)): \(message)"
        }
    }
}

/// Text items of one Keychain service, by account.
package protocol KeychainStore: Sendable {
    /// Returns the value of `account`, `nil` when there is no such item.
    ///
    /// - Throws: `KeychainError`, never a wait on a dialog when the caller refused interaction.
    func value(of account: String) async throws(KeychainError) -> String?

    /// Returns whether `account` has an item, without reading its value, so no dialog can come up.
    func contains(_ account: String) async throws(KeychainError) -> Bool

    /// Saves `value` under `account`, replacing an older one.
    func store(_ value: String, for account: String) async throws(KeychainError)

    /// Removes the item of `account`; a missing one is fine.
    func remove(_ account: String) async throws(KeychainError)

    /// Returns every account of the service, without reading a value.
    func accounts() async throws(KeychainError) -> [String]

    /// Returns the store for work nobody asked for at this moment, which fails rather than shows a dialog.
    func refusingDialogs() -> any KeychainStore
}

extension KeychainStore {
    package func refusingDialogs() -> any KeychainStore {
        self
    }
}
