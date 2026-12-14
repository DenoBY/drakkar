#if DEBUG
import DrakkarModel
import Foundation

/// The folders site-shots and promo make in the user's `~/Projects`, for paths that read as on any Mac, each marked as
/// the run's own (``SiteShotsScenario/marker(of:)``).
enum DemoFolders {
    /// The run's projects: their workspaces in ``SiteShotsScenario/worktreesFolder`` are the run's too.
    static var projects: [URL] {
        [SiteShotsScenario.projectFolder, SiteShotsScenario.extensionFolder, PromoScenario.apiFolder]
    }

    /// Removes what a run left and returns the folders it left alone: a folder without the marker is the user's own.
    ///
    /// Of the workspaces folder only the workspaces of ``projects`` and their trash go, and the folder itself once
    /// nothing else is in it: since a run that stopped midway left its marker, the user may have put their own there.
    static func clear() throws -> [URL] {
        let worktrees = SiteShotsScenario.worktreesFolder
        var usersOwn: [URL] = []
        for folder in projects + [SiteShotsScenario.scratchFolder, worktrees] where exists(folder) {
            guard exists(SiteShotsScenario.marker(of: folder)) else {
                usersOwn.append(folder)
                continue
            }
            if folder == worktrees {
                try clearWorkspaces(in: worktrees)
            } else {
                try FileManager.default.removeItem(at: folder)
            }
        }
        return usersOwn
    }

    private static func clearWorkspaces(in root: URL) throws {
        let ownFolders = projects.map { project in
            let key = WorktreeLocation.repoKey(
                name: project.lastPathComponent,
                commonDir: project.appending(path: ".git", directoryHint: .isDirectory)
            )
            return root.appending(path: key, directoryHint: .isDirectory)
        }
        for folder in ownFolders where exists(folder) {
            try FileManager.default.removeItem(at: folder)
        }
        let trash = root.appending(path: TrashedWorktree.rootTrashFolder, directoryHint: .isDirectory)
        for record in try contents(of: trash) where record.pathExtension == "json" {
            guard let trashed = TrashedWorktree.decode(try Data(contentsOf: record)),
                ownFolders.contains(where: { trashed.originalPath.hasPrefix($0.path(percentEncoded: false)) })
            else { continue }
            let entry = trash.appending(path: trashed.entry, directoryHint: .isDirectory)
            if exists(entry) { try FileManager.default.removeItem(at: entry) }
            try FileManager.default.removeItem(at: record)
        }
        if exists(trash), try contents(of: trash).isEmpty {
            try FileManager.default.removeItem(at: trash)
        }
        let leftOver = try contents(of: root).map(\.lastPathComponent)
        if leftOver.allSatisfy({ $0 == SiteShotsScenario.marker || $0 == ".DS_Store" }) {
            try FileManager.default.removeItem(at: root)
        }
    }

    private static func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
    }

    private static func contents(of folder: URL) throws -> [URL] {
        guard exists(folder) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
    }
}
#endif
