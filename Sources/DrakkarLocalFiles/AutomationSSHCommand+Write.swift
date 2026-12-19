import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension AutomationSSHCommand {
    /// Writes the command into `folder`, the folder and the file only for this user.
    ///
    /// - Throws: The error of the folder or of the file.
    package func write(in folder: URL) throws {
        try FileManager.default.createDirectory(
            at: folder,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try AtomicFile.write(
            Data(script.utf8),
            to: folder.appending(path: Self.fileName, directoryHint: .notDirectory),
            mode: 0o700
        )
    }
}
