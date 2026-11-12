import DrakkarRemote
import DrakkarServices
import DrakkarUI
import Foundation
import IOKit
import SystemConfiguration

/// What Settings › Machines says of this Mac: what it is, its system, this Drakkar's build and the user's own claude.
enum ThisMacFacts {
    /// The row of this Mac in the machine list: `MacBook Pro · always on`.
    static var listLine: String { "\(model) · always on" }

    /// The panel's facts but its projects, which the window counts: the system, Drakkar's build, Claude Code.
    ///
    /// - Parameter facts: Finds the claude the user's shell runs.
    /// - Returns: The facts.
    static func detail(_ facts: MacSetupFacts) async -> MachineDetail {
        var detail = MachineDetail()
        detail.system = system
        detail.architecture = architecture
        detail.hostVersion = HostBuildName.app()
        if let claude = await facts.claude() {
            detail.claude = ClaudeFacts(version: "\(claude.version)", ownPath: shown(claude.folder))
        }
        return detail
    }

    /// `macOS 27`, as this Mac's host tells its system.
    private static var system: String {
        "macOS \(ProcessInfo.processInfo.operatingSystemVersion.majorVersion)"
    }

    /// The architecture this build runs as: `arm64`, `x86_64`.
    private static var architecture: String {
        #if arch(arm64)
            "arm64"
        #else
            "x86_64"
        #endif
    }

    /// What this Mac is, such as `MacBook Pro`: its product name without the size and year, else the name in Sharing
    /// settings.
    private static var model: String {
        if let name = productName {
            let plain = name.split(separator: " (", maxSplits: 1).first.map(String.init) ?? name
            if !plain.isEmpty { return plain }
        }
        // From the configuration store: `Host.current()` resolves names and addresses too, which may wait on the
        // network.
        return SCDynamicStoreCopyComputerName(nil, nil) as String? ?? "Mac"
    }

    /// The product name the device tree holds, such as `MacBook Pro (14-inch, Nov 2023)`; `nil` on a Mac without.
    private static var productName: String? {
        let entry = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/product")
        guard entry != 0 else { return nil }
        defer { IOObjectRelease(entry) }
        let property = IORegistryEntryCreateCFProperty(entry, "product-name" as CFString, kCFAllocatorDefault, 0)
        guard let data = property?.takeRetainedValue() as? Data else { return nil }
        return String(decoding: data.prefix { $0 != 0 }, as: UTF8.self)
    }

    /// `folder` with `~` for the home folder: `~/.local/bin`.
    private static func shown(_ folder: URL) -> String {
        var path = folder.path(percentEncoded: false)
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        var home = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
        if home.hasSuffix("/") { home.removeLast() }
        if path == home { return "~" }
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
}
