import Foundation

/// The folders named on a launch's command line, as in `Drakkar ~/projects/app`.
///
/// AppKit opens nothing named in `argv` by itself: only Finder, `open -a` and the Dock send
/// folders through `application(_:open:)`.
package enum LaunchArguments {
    /// The paths among `arguments`, made absolute against `currentDirectory`.
    ///
    /// AppKit reads `-key value` pairs as defaults (Xcode passes `-NSDocumentRevisionsDebugMode YES`),
    /// so an option takes the argument after it along; `-psn_…` from old Launch Services stands alone.
    ///
    /// - Parameters:
    ///   - arguments: `argv`, the executable first.
    ///   - currentDirectory: The folder the launch ran in.
    /// - Returns: The paths in order; whether anything is there is for the caller to check.
    package static func paths(in arguments: [String], currentDirectory: URL) -> [URL] {
        var rest = arguments.dropFirst()
        var paths: [URL] = []
        while let argument = rest.popFirst() {
            if argument.hasPrefix("-psn_") || argument.isEmpty { continue }
            if argument.hasPrefix("-") {
                _ = rest.popFirst()
                continue
            }
            let url = URL(filePath: argument, directoryHint: .isDirectory, relativeTo: currentDirectory)
            paths.append(url.absoluteURL.standardizedFileURL)
        }
        return paths
    }
}
