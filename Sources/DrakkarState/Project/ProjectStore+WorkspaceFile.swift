import DrakkarCore
import DrakkarServices
import Foundation

/// Whether the repository's `.drakkar/workspace.json` goes to git: the Committed / Kept local choice.
package enum WorkspaceFileSharing: String, Sendable, Hashable, CaseIterable {
    case committed
    /// `.drakkar/` is in `info/exclude`: the file stays on this Mac.
    case keptLocal
}

extension ProjectStore {
    /// Reads whether `.drakkar/` is kept out of git.
    package func workspaceFileSharing() async -> WorkspaceFileSharing {
        guard let exclude = await excludeFile() else { return .committed }
        return await WorkspaceFiles.isExcluded(excludeFile: exclude) ? .keptLocal : .committed
    }

    /// Keeps `.drakkar/` out of git, or lets git see it again.
    ///
    /// - Returns: False, with a notice, when `info/exclude` could not be written.
    @discardableResult
    package func setWorkspaceFileSharing(_ sharing: WorkspaceFileSharing) async -> Bool {
        guard let exclude = await excludeFile() else {
            notice = .failure(title: "Not changed", detail: "The git folder of \(project.name) was not found.")
            return false
        }
        do {
            try await WorkspaceFiles.setExcluded(sharing == .keptLocal, excludeFile: exclude)
            return true
        } catch {
            notice = .failure(title: "Not changed", detail: Self.fileMessage(of: error))
            return false
        }
    }

    /// Save as .drakkar/workspace.json…: writes Drakkar's own setup, teardown and copy list to the
    /// repository.
    ///
    /// The commands are the user's own, so their hash is approved at once and the next workspace
    /// does not ask about them.
    ///
    /// - Returns: False, with a notice, when the file exists or could not be written.
    @discardableResult
    package func saveWorkspaceFile() async -> Bool {
        let settings = workspaceSettings()
        guard settings.source == .drakkar else { return false }
        let config = WorkspaceConfig(setup: settings.setup, teardown: settings.teardown, copy: settings.copy)
        do {
            try await WorkspaceFiles.createConfig(config, in: project.root)
        } catch WorkspaceFilesError.configExists {
            notice = .failure(
                title: "Not saved",
                detail: "\(WorkspaceConfig.relativePath) already exists; Drakkar does not overwrite it."
            )
            return false
        } catch {
            notice = .failure(title: "Not saved", detail: Self.fileMessage(of: error))
            return false
        }
        let commands = WorkspaceCommands(
            setup: config.setup,
            teardown: config.teardown,
            files: DrakkarFolder.fingerprints(in: project.root)
        )
        updatePreferences { entry in
            if !entry.approvedCommands.contains(commands) { entry.approvedCommands.append(commands) }
        }
        return true
    }

    /// What each copy pattern finds in the main checkout, for the list of Workspace settings.
    package func copyMatches(_ patterns: [String]) async -> [String: CopyMatch] {
        await WorkspaceFiles.preview(patterns, in: project.root)
    }

    /// Opens a new claude tab in the main checkout that starts with `prompt` already sent.
    ///
    /// - Returns: The pane of the new tab.
    @discardableResult
    package func startSetupAssistant(prompt: String) -> PaneModel {
        mode = .workspaces
        let tab = addTab(in: main.path, kind: .claude, start: .request(sessionID: UUID(), prompt: prompt))
        tab.rename("workspace setup")
        // `addTab` always puts one pane in the new tab.
        return tab.orderedPanes[0]
    }

    private static func fileMessage(of error: any Error) -> String {
        if case WorkspaceFilesError.writeFailed(let path, let reason) = error {
            return "Could not write \((path as NSString).abbreviatingWithTildeInPath): \(reason)"
        }
        if case WorkspaceFilesError.readFailed(let path, let reason) = error {
            return
                "Could not read \((path as NSString).abbreviatingWithTildeInPath), so it was left as it was: \(reason)"
        }
        return message(of: error)
    }

    private func excludeFile() async -> URL? {
        do {
            return try await services.git.gitPath("info/exclude", in: project.root)
        } catch {
            Self.log.error("No git folder: \(String(describing: error), privacy: .private)")
            return nil
        }
    }
}
