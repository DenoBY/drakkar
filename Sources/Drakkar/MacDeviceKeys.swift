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
            throw DeviceKeyFailure(sentence: ErrorText.of(error))
        }
    }

    func keep(_ keys: SecretValue) async throws(DeviceKeyFailure) {
        do throws(KeychainError) {
            try await keychain.store(keys.revealed, for: Self.account)
        } catch {
            throw DeviceKeyFailure(sentence: ErrorText.of(error))
        }
    }
}
