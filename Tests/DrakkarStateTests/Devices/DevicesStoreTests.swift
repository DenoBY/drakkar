import DrakkarModel
import DrakkarProtocol
import DrakkarRelayStandIns
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

nonisolated private final class PlayedHost: DevicesHost {
    private struct State {
        var calls: [String] = []
        var refusals: [String: HostError] = [:]
    }

    private let news = AsyncStream.makeStream(of: DevicesState.self)
    private let state = Mutex(State())
    let codes = Latch(isOpen: true)
    let expires = Timestamp(rawValue: 1_800_000_000_000)

    var calls: [String] { state.withLock { $0.calls } }

    func tell(_ state: DevicesState) { news.continuation.yield(state) }

    func refuse(_ call: String, with error: HostError?) { state.withLock { $0.refusals[call] = error } }

    private func answer(_ call: String) throws(HostError) {
        let refusal = state.withLock { state in
            state.calls.append(call)
            return state.refusals[call]
        }
        if let refusal { throw refusal }
    }

    func states() -> AsyncStream<DevicesState> { news.stream }

    func begin() async throws(HostError) -> DeviceCode {
        try answer("begin")
        await codes.wait()
        return DeviceCode(link: SecretValue("the link"), expires: expires)
    }

    func connect(_ request: UUID) async throws(HostError) -> DevicesState {
        try answer("connect")
        return DevicesState()
    }

    func cancel() async throws(HostError) -> DevicesState {
        try answer("cancel")
        return DevicesState()
    }

    func remove(_ device: String) async throws(HostError) -> DevicesState {
        try answer("remove")
        return DevicesState()
    }

    func unlock() async throws(HostError) -> DevicesState {
        try answer("unlock")
        return DevicesState()
    }
}

private func paired(_ id: String = "one", kind: DeviceKind = .iPhone) -> PairedDevice {
    PairedDevice(
        id: id,
        name: "iPhone 17",
        kind: kind,
        addedAt: Timestamp(rawValue: 0),
        isConnected: false,
        lastSeen: nil
    )
}

@MainActor
@Suite(.hangGuard)
struct DevicesStoreTests {
    private let host = PlayedHost()
    private let store: DevicesStore

    init() {
        store = DevicesStore(host: host)
        store.start()
    }

    private var waiting: DevicesStore.Pairing {
        .waiting(link: SecretValue("the link"), expires: host.expires.date)
    }

    private func tell(_ state: DevicesState, until isTaken: () -> Bool) async {
        host.tell(state)
        #expect(await eventually { isTaken() })
    }

    private func asking(_ id: UUID, _ code: String = "0396", kind: DeviceKind = .iPhone) -> DevicePairing {
        .asking(request: id, code: code, kind: kind, model: "iPhone 17", expires: host.expires)
    }

    private func request(_ id: UUID, _ code: String = "0396", kind: DeviceKind = .iPhone) -> DevicesStore.Request {
        DevicesStore.Request(id: id, code: code, kind: kind, expires: host.expires.date)
    }

    private func askedByADevice(_ kind: DeviceKind = .iPhone) async -> DevicesStore.Request {
        store.open()
        await tell(DevicesState()) { store.pairing == waiting }
        let request = request(UUID(), kind: kind)
        await tell(DevicesState(pairing: asking(request.id, kind: kind))) { store.pairing == .asking(request) }
        return request
    }

    @Test func pageWithoutDevicesShowsACodeOnceTheHostToldSo() async {
        store.open()
        #expect(store.pairing == nil)
        #expect(!store.canAdd)
        await tell(DevicesState()) { store.pairing == waiting }
        #expect(host.calls == ["begin"])
    }

    @Test func pageWithDevicesShowsACodeOnlyWhenAsked() async {
        store.open()
        await tell(DevicesState(devices: [paired()])) { store.hasDevices }
        #expect(store.pairing == nil)
        store.showCode()
        #expect(store.pairing == .preparing)
        #expect(await eventually { store.pairing == waiting })
        store.stopPairing()
        #expect(store.pairing == nil)
        #expect(await eventually { host.calls == ["begin", "cancel"] })
    }

    @Test func closedPageAsksForNoCode() async {
        store.leave()
        await tell(DevicesState()) { store.canAdd }
        #expect(store.pairing == nil)
        #expect(host.calls.isEmpty)
    }

    @Test func endOfTheCodeBeforeIsNotTheEndOfTheNewOne() async {
        store.open()
        await tell(DevicesState(devices: [paired()], pairing: .over(.cancelled))) { store.hasDevices }
        store.showCode()
        #expect(await eventually { store.pairing == waiting })
        await tell(DevicesState(devices: [paired()], pairing: .waiting(expires: host.expires))) { true }
        await tell(DevicesState(devices: [paired()], pairing: .over(.expired))) {
            store.pairing == .over(why: "This code has expired.")
        }
    }

    @Test(arguments: [
        (DeviceKind.iPhone, "Cancelled on the iPhone."), (.iPad, "Cancelled on the iPad."),
        (DeviceKind(rawValue: "Vision"), "Cancelled on the device."),
    ])
    func cancelOnTheDeviceNamesItsKind(_ kind: DeviceKind, _ why: String) async {
        _ = await askedByADevice(kind)
        await tell(DevicesState(pairing: .over(.cancelledOnDevice))) { store.pairing == .over(why: why) }
    }

    @Test func connectedDeviceTakesThePlaceOfTheCode() async {
        let request = await askedByADevice()
        store.connect(request)
        store.connect(request)
        #expect(store.isConnecting(request))
        #expect(await eventually { host.calls == ["begin", "connect"] })
        await tell(DevicesState(devices: [paired()])) { store.pairing == nil }
        #expect(store.devices.map(\.name) == ["iPhone 17"])
        #expect(host.calls == ["begin", "connect"])
    }

    @Test func deviceThatAsksAgainWithOtherDigitsIsAskedAboutAnew() async {
        let first = await askedByADevice()
        host.refuse("connect", with: .refused(.requestIsOver))
        let again = request(UUID(), "7350")
        await tell(DevicesState(pairing: asking(again.id, "7350"))) { store.pairing == .asking(again) }
        store.connect(first)
        #expect(await eventually { !store.isConnecting(first) })
        #expect(store.pairing == .asking(again))
        store.connect(again)
        #expect(await eventually { store.pairing == .over(why: "This code is over. Show a new one.") })
    }

    @Test func deviceThatIsNotSavedMayBeConnectedAgain() async {
        let request = await askedByADevice()
        host.refuse("connect", with: .refused(.devicesNotSaved))
        store.connect(request)
        #expect(await eventually { store.failure == "Drakkar could not save its list of devices." })
        #expect(store.pairing == .asking(request))
        #expect(!store.isConnecting(request))
    }

    @Test func codeThatComesAfterThePageWasLeftIsCancelledToo() async {
        host.codes.close()
        store.open()
        await tell(DevicesState()) { store.pairing == .preparing }
        #expect(await eventually { host.calls == ["begin"] })
        store.leave()
        #expect(await eventually { host.calls == ["begin", "cancel"] })
        host.codes.open()
        #expect(await eventually { host.calls == ["begin", "cancel", "cancel"] })
        #expect(store.pairing == nil)
    }

    @Test func refusedCodeIsOneClickFromAnother() async {
        host.refuse("begin", with: .refused(.relayNotReached))
        store.open()
        await tell(DevicesState()) {
            store.pairing == .over(why: "Drakkar can't reach its relay. Check the network and try again.")
        }
        #expect(host.calls == ["begin"])
        host.refuse("begin", with: nil)
        store.showCode()
        #expect(await eventually { store.pairing == waiting })
    }

    @Test func keysRefusedAreToldOnceAndAskedForAgain() async {
        let trouble = DevicesTrouble.keysRefused(reason: "Allow it.")
        host.refuse("begin", with: .refused(.deviceKeysRefused))
        store.open()
        await tell(DevicesState(trouble: trouble)) { store.pairing == .over(why: "Allow it.") }
        #expect(store.problem == nil)
        store.stopPairing()
        await tell(DevicesState(devices: [paired()], trouble: trouble)) { store.hasDevices }
        #expect(store.problem?.canRetry == true)
        #expect(store.problem?.detail == "Allow it. Your devices can't connect until then.")
        store.unlock()
        #expect(store.isUnlocking)
        #expect(await eventually { !store.isUnlocking })
        #expect(host.calls.last == "unlock")
    }

    @Test func aDrakkarTooOldIsToldOnce() async {
        let words = "Update Drakkar to keep your devices connected."
        host.refuse("begin", with: .refused(.drakkarTooOld))
        store.open()
        await tell(DevicesState(trouble: .updateRequired)) { store.pairing == .over(why: words) }
        #expect(store.problem == nil)
        store.stopPairing()
        await tell(DevicesState(devices: [paired()], trouble: .updateRequired)) { store.hasDevices }
        #expect(store.problem?.title == words && store.problem?.detail == nil && store.problem?.canRetry == false)
    }

    @Test func listThatIsNotReadTakesNoDevice() async {
        store.open()
        await tell(DevicesState(trouble: .fileUnreadable)) { store.problem != nil }
        #expect(!store.canAdd)
        #expect(store.pairing == nil)
        #expect(host.calls.isEmpty)
    }

    @Test func fullListTakesNoMore() async {
        store.open()
        let devices = (0..<DeviceLimits.devices).map { paired("\($0)") }
        await tell(DevicesState(devices: devices)) { store.isFull }
        #expect(!store.canAdd)
        await tell(DevicesState(devices: Array(devices.dropLast()))) { store.canAdd }
    }

    @Test func removalThatIsNotSavedIsTold() async throws {
        await tell(DevicesState(devices: [paired()])) { store.hasDevices }
        store.confirmRemove()
        store.askToRemove(try #require(store.devices.first))
        store.cancelRemove()
        store.confirmRemove()
        #expect(host.calls.isEmpty)
        host.refuse("remove", with: .notFound)
        store.askToRemove(try #require(store.devices.first))
        store.confirmRemove()
        #expect(await eventually { host.calls == ["remove"] })
        host.refuse("remove", with: .refused(.devicesNotSaved))
        store.askToRemove(try #require(store.devices.first))
        store.confirmRemove()
        #expect(store.removing == nil)
        let told =
            "Drakkar could not save its list of devices. The iPhone is disconnected, but can come back when Drakkar "
            + "restarts."
        #expect(await eventually { store.failure == told })
        store.leave()
        #expect(store.failure == nil)
    }

    @Test func deviceThatLeftByItselfIsNoLongerAskedAbout() async throws {
        await tell(DevicesState(devices: [paired(), paired("two")])) { store.devices.count == 2 }
        store.askToRemove(try #require(store.devices.first))
        await tell(DevicesState(devices: [paired("two")])) { store.removing == nil }
    }

    @Test func deviceRemovedHereStaysListedUntilItIsRemovedEverywhere() async {
        let leaving = LeavingDevice(
            id: "one",
            name: "",
            kind: .iPad,
            removedAt: Timestamp(rawValue: 0),
            isRelayTold: false,
            untoldServers: ["dev-1"]
        )
        await tell(DevicesState(devices: [paired()], leaving: [leaving])) { store.devices.count == 2 }
        #expect(store.devices.map(\.canBeRemoved) == [true, false])
        #expect(store.devices.last?.name == "iPad")
    }
}

@MainActor
@Suite(.hangGuard)
struct DevicesStoreOnTheHostTests {
    @Test func phoneIsPairedConnectsAndIsRemoved() async throws {
        let mac = try DevicesStand()
        let store = DevicesStore(host: HostDevices(client: mac.machines.thisMac.client))
        store.start()
        store.open()
        let link = try #require(
            await eventuallyRead { if case .waiting(let link, _) = store.pairing { link } else { nil } }
        )
        let phone = try mac.phone()
        async let answer = phone.pair(with: link.revealed)
        let request = try #require(
            await eventuallyRead { if case .asking(let request) = store.pairing { request } else { nil } }
        )
        #expect(request.code == phone.code)
        #expect(request.kind == .iPhone)
        store.connect(request)
        let paired = try await answer.get()
        #expect(await eventually { store.pairing == nil && store.hasDevices })
        let connection = try await phone.enter(paired)
        let client = try await phone.call(paired, link.revealed, on: connection)
        #expect(await eventually { store.devices.first?.line(now: Date()) == "Connected" })
        store.askToRemove(try #require(store.devices.first))
        store.confirmRemove()
        #expect(await eventually { !store.hasDevices })
        await client.disconnect()
        // Without a device the open page shows the next code by itself.
        #expect(await eventually { if case .waiting = store.pairing { true } else { false } })
        store.leave()
        store.stop()
        await mac.stop()
    }

    @Test func cancelOnTheMacEndsTheCodeForThePhone() async throws {
        let mac = try DevicesStand()
        let store = DevicesStore(host: HostDevices(client: mac.machines.thisMac.client))
        store.start()
        store.open()
        for _ in 0..<2 {
            let link = try #require(
                await eventuallyRead { if case .waiting(let link, _) = store.pairing { link } else { nil } }
            )
            let phone = try mac.phone()
            async let answer = phone.pair(with: link.revealed)
            #expect(await eventually { if case .asking = store.pairing { true } else { false } })
            store.refuseRequest()
            #expect(try await answer == .failure(.cancelledOnMac))
            #expect(await eventually { store.pairing == .over(why: "Cancelled, not connected.") })
            store.showCode()
        }
        store.stop()
        await mac.stop()
    }
}
