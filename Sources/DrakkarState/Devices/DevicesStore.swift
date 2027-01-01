import DrakkarModel
import DrakkarProtocol
import Foundation
import Observation

package protocol DevicesHost: Sendable {
    func states() -> AsyncStream<DevicesState>
    func begin() async throws(HostError) -> DeviceCode
    func connect(_ request: UUID) async throws(HostError) -> DevicesState
    func cancel() async throws(HostError) -> DevicesState
    func remove(_ device: String) async throws(HostError) -> DevicesState
    func unlock() async throws(HostError) -> DevicesState
}

extension HostDevices: DevicesHost {}

@Observable
package final class DevicesStore {
    package struct Request: Hashable, Sendable {
        package let id: UUID
        package let code: String
        package let kind: DeviceKind
        package let expires: Date
    }

    package enum Pairing: Hashable, Sendable {
        case preparing
        case waiting(link: SecretValue, expires: Date)
        case asking(Request)
        case over(why: String)
    }

    private enum Attempt {
        case preparing
        case shown(DeviceCode)
        case refused(HostError)
    }

    /// `nil` until the host told of them.
    private var list: DevicesState?
    package private(set) var failure: String?
    package private(set) var isUnlocking = false
    package private(set) var removing: ListedDevice?
    private var attempt: Attempt?
    /// The last code the host told of: the end it tells of before that is the end of the code before.
    private var toldCode: Timestamp?
    private var askedKind: DeviceKind?
    private var connecting: UUID?
    @ObservationIgnored private var turn = 0
    @ObservationIgnored private var isOpen = false
    @ObservationIgnored private var following: Task<Void, Never>?
    @ObservationIgnored private let host: any DevicesHost

    private static let log = DrakkarLog(.machines)

    package init(host: any DevicesHost) {
        self.host = host
    }

    isolated deinit {
        following?.cancel()
    }

    package func start() {
        guard following == nil else { return }
        let states = host.states()
        following = Task { [weak self] in
            for await state in states {
                guard !Task.isCancelled else { return }
                self?.take(state)
            }
        }
    }

    func stop() {
        following?.cancel()
        following = nil
    }

    // MARK: - What the page shows

    package var pairing: Pairing? {
        switch attempt {
        case nil: return nil
        case .preparing: return .preparing
        case .refused(let error): return .over(why: why(error))
        case .shown(let code):
            let waiting = Pairing.waiting(link: code.link, expires: code.expires.date)
            guard toldCode == code.expires else { return waiting }
            switch list?.pairing {
            case .asking(let id, let digits, let kind, _, let expires):
                return .asking(Request(id: id, code: digits, kind: kind, expires: expires.date))
            case .over(let end): return .over(why: DevicesWords.why(end, kind: askedKind))
            case .waiting, nil: return waiting
            }
        }
    }

    package var devices: [ListedDevice] {
        guard let list else { return [] }
        return list.devices.map(ListedDevice.init) + list.leaving.map(ListedDevice.init)
    }

    /// Whether `device` is known to have been removed, `nil` for no device.
    func isRemoved(_ device: String?) -> Bool {
        guard let device, let list else { return false }
        return !list.devices.contains { $0.id == device }
    }

    package var hasDevices: Bool { list?.devices.isEmpty == false }
    var isKnownToHaveNone: Bool { list?.devices.isEmpty == true }

    /// `nil` too for one that the code asked for already tells.
    package var problem: DevicesProblem? {
        if case .refused(let error) = attempt {
            if keysRefusal(behind: error) != nil { return nil }
            if case .refused(.drakkarTooOld) = error, list?.trouble == .updateRequired { return nil }
        }
        return list?.trouble.map(DevicesProblem.init)
    }

    private func why(_ error: HostError) -> String { keysRefusal(behind: error) ?? ErrorText.of(error) }

    private func keysRefusal(behind error: HostError) -> String? {
        guard case .refused(.deviceKeysRefused) = error, case .keysRefused(let reason) = list?.trouble else {
            return nil
        }
        return reason
    }

    package var isFull: Bool { (list?.devices.count ?? 0) >= DeviceLimits.devices }

    package var canAdd: Bool { list != nil && !isFull && list?.trouble != .fileUnreadable }

    package func isConnecting(_ request: Request) -> Bool { connecting == request.id }

    // MARK: - The page

    package func open() {
        isOpen = true
        showCodeForFirstDevice()
    }

    package func leave() {
        isOpen = false
        failure = nil
        removing = nil
        stopPairing()
    }

    // MARK: - Pairing

    package func showCode() {
        turn += 1
        attempt = .preparing
        (failure, askedKind, connecting) = (nil, nil, nil)
        Task { [turn] in
            do throws(HostError) {
                let code = try await host.begin()
                guard turn == self.turn else { return await forgetUnlessReplaced() }
                attempt = .shown(code)
            } catch {
                guard turn == self.turn else { return }
                Self.log.error("No code to pair a device with", error: error)
                attempt = .refused(error)
            }
        }
    }

    /// The code may have come after the Cancel that was for it.
    private func forgetUnlessReplaced() async {
        if attempt == nil { await cancelOnHost() }
    }

    package func stopPairing() {
        guard attempt != nil else { return }
        turn += 1
        attempt = nil
        Task { await cancelOnHost() }
    }

    package func refuseRequest() {
        Task { await cancelOnHost() }
    }

    private func cancelOnHost() async {
        do throws(HostError) {
            _ = try await host.cancel()
        } catch {
            Self.log.error("The code to pair a device with is not cancelled", error: error)
        }
    }

    package func connect(_ request: Request) {
        guard connecting != request.id else { return }
        (connecting, failure) = (request.id, nil)
        Task {
            do throws(HostError) {
                _ = try await host.connect(request.id)
            } catch {
                guard connecting == request.id else { return }
                connecting = nil
                Self.log.error("A device is not connected", error: error)
                guard case .refused(.requestIsOver) = error else {
                    failure = ErrorText.of(error)
                    return
                }
                if pairing == .asking(request) { attempt = .refused(error) }
            }
        }
    }

    // MARK: - Remove

    package func askToRemove(_ device: ListedDevice) {
        removing = device
    }

    package func cancelRemove() {
        removing = nil
    }

    package func confirmRemove() {
        guard let device = removing else { return }
        (removing, failure) = (nil, nil)
        Task {
            do throws(HostError) {
                _ = try await host.remove(device.id)
            } catch {
                // It left by itself meanwhile.
                if case .notFound = error { return }
                Self.log.error("A device is not removed", error: error)
                failure = DevicesWords.removeFailed(error, kind: device.kind)
            }
        }
    }

    // MARK: - Keys

    package func unlock() {
        guard !isUnlocking else { return }
        (isUnlocking, failure) = (true, nil)
        Task {
            do throws(HostError) {
                _ = try await host.unlock()
            } catch {
                Self.log.error("The keys for devices are not asked for", error: error)
                failure = ErrorText.of(error)
            }
            isUnlocking = false
        }
    }

    // MARK: - From the host

    private func take(_ state: DevicesState) {
        list = state
        switch state.pairing {
        case .waiting(let expires): toldCode = expires
        case .asking(_, _, let kind, _, let expires): (toldCode, askedKind) = (expires, kind)
        case nil:
            if case .shown(let code) = attempt, toldCode == code.expires { attempt = nil }
        case .over: break
        }
        if let device = removing, !state.devices.contains(where: { $0.id == device.id }) { removing = nil }
        showCodeForFirstDevice()
    }

    private func showCodeForFirstDevice() {
        guard isOpen, attempt == nil, canAdd, list?.devices.isEmpty == true else { return }
        showCode()
    }
}
