import Darwin
import DrakkarHost
import DrakkarModel
import Foundation
import os

/// The engine's platform on macOS.
package struct DarwinPlatform: HostPlatform {
    /// Moves an item to a trash.
    package typealias Trash = @Sendable (URL) throws -> Void

    package let system: HostSystem
    package let log: any HostLog
    package let processes: any ProcessRunner
    package let watcher: (any FolderWatcher)?
    private let moveToTrash: Trash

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
    package init(
        processes: any ProcessRunner,
        trash: @escaping Trash = finderTrash,
        watcher: any FolderWatcher = FSEventsWatcher()
    ) {
        system = HostSystem(os: "macos", arch: Self.machine())
        log = DarwinLog(logger: Logger(subsystem: "dev.drakkar", category: "host"))
        self.processes = processes
        self.watcher = watcher
        moveToTrash = trash
    }

    package func trash(_ item: URL) throws {
        try moveToTrash(item)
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

private struct DarwinLog: HostLog {
    let logger: Logger

    func error(_ message: String) {
        logger.error("\(message, privacy: .public)")
    }

    func error(_ message: String, detail: String) {
        logger.error("\(message, privacy: .public): \(detail, privacy: .private)")
    }
}
