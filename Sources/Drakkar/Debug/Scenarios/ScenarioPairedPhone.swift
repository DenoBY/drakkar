#if DEBUG
import DrakkarLink
import DrakkarProtocol
import DrakkarRelayStandIns
import DrakkarState
import Foundation

extension ScenarioContext {
    func pairAPhone() async throws {
        let network = try found(app.relay, "the stand-in relay").network
        let devices = HostDevices(client: app.store.machines.thisMac.client)
        let address = RelayAddress.drakkar
        try await prepare("An iPhone is paired with this Mac") {
            for await state in devices.states() {
                guard state.devices.isEmpty else { return }
                break
            }
            let phone = try PhoneStandIn(address: address.host) { room in
                try await network.open(address, room: room, through: nil)
            }
            let link = try await devices.begin().link.revealed
            let answer = Task { try await phone.pair(with: link) }
            for await state in devices.states() {
                guard case .asking(let request, _, _, _, _)? = state.pairing else { continue }
                _ = try await devices.connect(request)
                break
            }
            _ = try await answer.value.get()
        }
    }
}
#endif
