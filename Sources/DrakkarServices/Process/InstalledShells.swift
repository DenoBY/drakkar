import Foundation

/// The shells Settings › Terminal offers besides the login shell: the usual ones this Mac has.
package enum InstalledShells {
    private static let known = [
        "/bin/zsh", "/bin/bash", "/opt/homebrew/bin/bash", "/opt/homebrew/bin/fish", "/usr/local/bin/fish",
        "/opt/homebrew/bin/nu",
    ]

    /// The known shells that are programs on this Mac, in their order.
    package static func onThisMac() -> [String] {
        known.filter { FileManager.default.isExecutableFile(atPath: $0) }
    }
}
