import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Where a program to start lies on this machine.
package enum ProgramSearch {
    // Apps started from Finder get launchd's short PATH without Homebrew, where git usually lives.
    private static let fallbackSearchPaths = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]

    /// Finds `executable`, a path or a name looked up in the folders of `searchPath`, then in the usual ones.
    ///
    /// - Returns: The program; `nil` when there is none that can run.
    package static func find(_ executable: String, searchPath: String?) -> URL? {
        let manager = FileManager.default
        if executable.contains("/") {
            return manager.isExecutableFile(atPath: executable) ? URL(filePath: executable) : nil
        }
        let folders = (searchPath ?? "").split(separator: ":").map(String.init) + fallbackSearchPaths
        for folder in folders where !folder.isEmpty {
            let candidate = folder.hasSuffix("/") ? folder + executable : "\(folder)/\(executable)"
            if manager.isExecutableFile(atPath: candidate) { return URL(filePath: candidate) }
        }
        return nil
    }
}
