import DrakkarHost
import DrakkarModel
import DrakkarServices

struct MacDeviceKeys: DeviceKeyStore {
    private static let account = "keys"

    let keychain: any KeychainStore

    func keys(mayAsk: Bool) async throws(DeviceKeyFailure) -> SecretValue? {
        do throws(KeychainError) {
            let store = mayAsk ? keychain : keychain.refusingDialogs()
            return try await store.value(of: Self.account).map(SecretValue.init)
        } catch {
            throw Self.failure(error)
        }
    }

    func keep(_ keys: SecretValue) async throws(DeviceKeyFailure) {
        do throws(KeychainError) {
            try await keychain.store(keys.revealed, for: Self.account)
        } catch {
            throw Self.failure(error)
        }
    }

    /// The words of a connection's secret, which the user sets, do not fit keys Drakkar makes itself.
    private static func failure(_ error: KeychainError) -> DeviceKeyFailure {
        let sentence =
            switch error {
            case .needsPermission: "macOS has to ask you first."
            case .noAnswer: "Keychain did not answer in time."
            case .notText: "The keys in Keychain are damaged: delete them in Keychain Access."
            default: ErrorText.of(error)
            }
        return DeviceKeyFailure(sentence: sentence)
    }
}
