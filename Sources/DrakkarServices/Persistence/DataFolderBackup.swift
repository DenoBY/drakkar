import Foundation
import os

/// A copy of Drakkar's data folder, made next to it before this Drakkar first writes over a file of an older layout:
/// going back to an older Drakkar is putting the copy back, as an older Drakkar does not read the newer files.
package struct DataFolderBackup: Sendable {
    /// The data folder.
    package let folder: URL

    private static let log = Logger(subsystem: "dev.drakkar", category: "app")

    package init(folder: AppSupportFolder) {
        self.folder = folder.url
    }

    /// The copy kept before the files took layout `version`: `<data folder> backup before format <version>` next to
    /// the data folder.
    package func copy(beforeFormat version: Int) -> URL {
        let name = "\(folder.lastPathComponent) backup before format \(version)"
        return folder.deletingLastPathComponent().appending(path: name, directoryHint: .isDirectory)
    }

    /// Copies the data folder once before the files take layout `version`; a copy made before stays as it is.
    ///
    /// The copy is made under a temporary name of its own and takes the copy's name once whole, so a copy cut short
    /// is never taken for one, and two processes that start at once each make a whole one, the first kept. Sockets and
    /// pipes, which only a running Drakkar uses, are left out; files are cloned where the disk can, folders keep their
    /// permissions.
    ///
    /// - Parameter version: The layout the files are about to take.
    /// - Returns: True when the copy is there; false when it could not be made, and the older files must then stay.
    package func make(beforeFormat version: Int) -> Bool {
        let target = copy(beforeFormat: version)
        let files = FileManager.default
        if files.fileExists(atPath: target.path(percentEncoded: false)) { return true }
        let partial = target.deletingLastPathComponent()
            .appending(path: ".\(target.lastPathComponent).\(UUID().uuidString).partial", directoryHint: .isDirectory)
        defer { try? files.removeItem(at: partial) }
        do {
            try copyFolder(folder, to: partial)
            try files.moveItem(at: partial, to: target)
            Self.log.notice("Data folder backed up before format \(version, privacy: .public)")
            return true
        } catch {
            // Another process made the copy first: it is as whole as this one.
            if files.fileExists(atPath: target.path(percentEncoded: false)) { return true }
            Self.log.error("Data folder not backed up: \(String(describing: error), privacy: .private)")
            return false
        }
    }

    private func copyFolder(_ source: URL, to target: URL) throws {
        let files = FileManager.default
        let permissions = try files.attributesOfItem(atPath: source.path(percentEncoded: false))[.posixPermissions]
        try files.createDirectory(
            at: target,
            withIntermediateDirectories: false,
            attributes: permissions.map { [.posixPermissions: $0] }
        )
        let items = try files.contentsOfDirectory(
            at: source,
            includingPropertiesForKeys: [.fileResourceTypeKey],
            options: []
        )
        for item in items {
            let destination = target.appending(path: item.lastPathComponent)
            switch try item.resourceValues(forKeys: [.fileResourceTypeKey]).fileResourceType {
            case .directory:
                try copyFolder(item, to: destination)
            case .regular:
                try files.copyItem(at: item, to: destination)
            case .symbolicLink:
                let link = try files.destinationOfSymbolicLink(atPath: item.path(percentEncoded: false))
                try files.createSymbolicLink(atPath: destination.path(percentEncoded: false), withDestinationPath: link)
            default:
                // A socket or a pipe of a running Drakkar: nothing in it to keep.
                continue
            }
        }
    }
}
