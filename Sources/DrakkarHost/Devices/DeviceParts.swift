import DrakkarLink
import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

package protocol DevicePairSource: Sendable {
    /// Every pair at once, then again at each change.
    func pairs() -> AsyncStream<[DevicePair]>

    /// Must not wait for the pair to go: its connection ends only once this returned.
    func heard(_ news: RelayNews, of pair: DevicePair) async
}

package struct NoDevicePairs: DevicePairSource {
    package init() {}

    package func pairs() -> AsyncStream<[DevicePair]> {
        AsyncStream { $0.finish() }
    }

    package func heard(_ news: RelayNews, of pair: DevicePair) async {}
}

package struct OwnDevices: Sendable {
    package var keys: any DeviceKeyStore
    package var machine: MachineFingerprintSource
    package var machineName: @Sendable () -> String

    package init(
        keys: any DeviceKeyStore,
        machine: @escaping MachineFingerprintSource,
        machineName: @escaping @Sendable () -> String
    ) {
        self.keys = keys
        self.machine = machine
        self.machineName = machineName
    }
}

package struct DeviceParts: Sendable {
    package enum Pairs: Sendable {
        case own(OwnDevices)
        case trusted(ServerDeviceFiles)
        case given(any DevicePairSource)
    }

    package var pairs: Pairs
    package var proxy: ConnectionProxySource

    package init(pairs: any DevicePairSource, proxy: @escaping ConnectionProxySource) {
        self.pairs = .given(pairs)
        self.proxy = proxy
    }

    package init(own: OwnDevices, proxy: @escaping ConnectionProxySource) {
        pairs = .own(own)
        self.proxy = proxy
    }

    package init(trusted files: ServerDeviceFiles, proxy: @escaping ConnectionProxySource) {
        pairs = .trusted(files)
        self.proxy = proxy
    }
}

/// Of a server whose disk refused their folder: without it a Mac would hear that the server is too old for the calls.
struct RefusedDevicesService: CallService {
    var group: String { DeviceCall.group }

    func answer(_ call: HostCall) async throws -> CallReply {
        throw HostError.refused(.noDevicesFolder)
    }
}

package struct DeviceLinkSeams: Sendable {
    package var address = RelayAddress.drakkar
    private(set) var build: String?
    package var now: @Sendable () -> ContinuousClock.Instant = { .now }
    package var date: @Sendable () -> Date = { Date() }
    package var pause: @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    package var random: @Sendable () -> Double = { .random(in: 0...1) }

    package init() {}

    func naming(_ build: String) -> Self {
        var seams = self
        seams.build = build
        return seams
    }
}
