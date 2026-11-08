#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension URL {
    /// A file URL for an absolute `path`, or `nil` when `path` is empty or relative.
    ///
    /// `URL(filePath:)` resolves those against the app's working directory, which is never what a
    /// hook payload or a registry file meant.
    package init?(absolutePath path: String, isDirectory: Bool) {
        guard path.hasPrefix("/") else { return nil }
        self.init(filePath: path, directoryHint: isDirectory ? .isDirectory : .notDirectory)
    }
}
