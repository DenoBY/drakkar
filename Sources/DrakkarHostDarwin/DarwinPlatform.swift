import Darwin
import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import Foundation
import IOKit

/// The engine's platform on macOS.
package struct DarwinPlatform: HostPlatform {
    /// Moves an item to a trash.
    package typealias Trash = @Sendable (URL) throws -> Void

    package let system: HostSystem
    package let log: DrakkarLog
    package let processes: any ProcessRunner
    package let watcher: (any FolderWatcher)?
    package let follower: any FileFollower
    package let shell: String
    package let sleepHold: (any SleepHold)?
    package let lid: (any LidState)?
    package let power: (any PowerSource)?
    package let relay: any RelayNetwork
    package let terminals: any HostTerminals
    private let moveToTrash: Trash
    package let removesWhatTrashRefuses: Bool

    /// The Finder's Trash of the item's volume.
    package static let finderTrash: Trash = { item in
        try FileManager.default.trashItem(at: item, resultingItemURL: nil)
    }

    /// Creates the platform.
    ///
    /// - Parameters:
    ///   - processes: The app's process runner, which the engine shares: the same environment and the same
    ///     way of stopping what it starts.
    ///   - trash: Where removed items go; a scenario passes its own.
    ///   - watcher: Follows folders; FSEvents unless a test passes its own.
    ///   - follower: Follows growing files; through `watcher` and their writes unless a test passes its own.
    ///   - shell: The login shell of setup and teardown: the one the app was started with, as its terminals use.
    ///   - sleepHold: Keeps the Mac awake while it works; a power assertion unless a test passes its own.
    ///   - lid: Tells what closing the lid does; none unless given, as the app's own host's ``MacLidState``.
    ///   - power: Tells what powers the Mac; nothing unless given, as this Mac's own ``MacPowerSource``.
    ///   - networkChanges: Yields when another network came or the Mac woke; nothing unless given.
    ///   - relay: Where paired devices reach it; the relay's own address unless a scenario passes its own.
    ///   - removesWhatTrashRefuses: Whether what `trash` does not take is removed: for a test's trash that takes
    ///     nothing; never for the user's, whose user takes back from it what went there.
    ///   - terminals: The terminals of the app's windows; ones nobody else can read unless given.
    package init(
        processes: any ProcessRunner,
        trash: @escaping Trash = finderTrash,
        watcher: any FolderWatcher = FSEventsWatcher(),
        follower: (any FileFollower)? = nil,
        shell: String = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh",
        sleepHold: (any SleepHold)? = nil,
        lid: (any LidState)? = nil,
        power: (any PowerSource)? = nil,
        networkChanges: @escaping @Sendable () -> AsyncStream<Void> = { AsyncStream { $0.finish() } },
        relay: (any RelayNetwork)? = nil,
        removesWhatTrashRefuses: Bool = false,
        terminals: any HostTerminals = DirectTerminals()
    ) {
        self.shell = shell
        system = HostSystem(os: "macos", arch: Self.machine())
        let log = Self.log
        self.log = log
        self.processes = processes
        self.watcher = watcher
        self.follower = follower ?? WatchedFileFollower(watcher: watcher, writes: OpenFileWrites.of)
        self.sleepHold = sleepHold ?? PowerAssertionHold(log: { log.error($0) })
        self.lid = lid
        self.power = power
        self.relay = relay ?? DarwinRelayNetwork(networkChanges: networkChanges)
        moveToTrash = trash
        self.removesWhatTrashRefuses = removesWhatTrashRefuses
        self.terminals = terminals
    }

    package func trash(_ item: URL) throws {
        try moveToTrash(item)
    }

    /// Swaps with `renamex_np(RENAME_SWAP)`.
    package func exchange(_ first: String, _ second: String) -> Int32? {
        renamex_np(first, second, UInt32(RENAME_SWAP)) == 0 ? nil : errno
    }

    package func processStart(of pid: Int32) -> ProcessStart {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return .gone }
        return .at(
            Date(timeIntervalSince1970: Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000)
        )
    }

    package func folderName(ofRealPath realPath: String) -> String {
        PathKey.withoutPrivate(realPath)
    }

    /// The CPU `uname` reports, named as Linux names it: `aarch64` for Apple silicon.
    static func machine() -> String {
        var name = utsname()
        guard uname(&name) == 0 else { return "unknown" }
        let machine = withUnsafeBytes(of: &name.machine) { bytes in
            String(validating: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
        return machine == "arm64" ? "aarch64" : machine ?? "unknown"
    }
}

extension DarwinPlatform {
    /// This Mac: `macOS 27`, its zone, launchd rather than systemd, and what it is, such as `MacBook Pro`.
    package func machineFacts() async -> HostMachine {
        HostMachine(
            system: "macOS \(ProcessInfo.processInfo.operatingSystemVersion.majorVersion)",
            systemd: nil,
            timeZone: TimeZone.current.identifier,
            model: Self.model
        )
    }

    /// What this Mac is: the product name of its device tree without the size and year, `MacBook Pro` of
    /// `MacBook Pro (14-inch, Nov 2023)`; `nil` on a Mac without one.
    static var model: String? {
        let entry = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/product")
        guard entry != 0 else { return nil }
        defer { IOObjectRelease(entry) }
        let property = IORegistryEntryCreateCFProperty(entry, "product-name" as CFString, kCFAllocatorDefault, 0)
        guard let data = property?.takeRetainedValue() as? Data,
            let name = String(bytes: data.prefix { $0 != 0 }, encoding: .utf8)
        else { return nil }
        let plain = name.split(separator: " (", maxSplits: 1).first.map(String.init) ?? name
        return plain.isEmpty ? nil : plain
    }

    /// The host's log, for a part of the app built before its platform too.
    package static let log = DrakkarLog(.host)
}
