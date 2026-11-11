import DrakkarModel
import DrakkarProtocol
import DrakkarState
import DrakkarUI
import Foundation

/// Remove <project> from <server> as the window shows it: the card with what the place's folder would lose, as the
/// server tells it, and the removal into the server's Trash.
extension PlaceSheets {
    /// Shows Remove <project> from <server> for the project at `root` on this Mac.
    package func removeFrom(projectAt root: URL, on server: String) {
        Task { [weak self] in
            guard let model = await self?.removalModel(ofProjectAt: root, on: server) else { return }
            self?.machines?.kit.show(MachineSheets.card(of: model))
        }
    }

    /// The card's model for the place of the project at `root` on `server`; `nil` when the server has not answered or
    /// keeps no place of it, which is logged.
    package func removalModel(ofProjectAt root: URL, on server: String) async -> RemoveFromMachineModel? {
        guard let app, let found = await app.placeRemovalFacts(ofProjectAt: root, on: server) else {
            Self.log.error("Remove from: \(server, privacy: .private) did not tell what its place holds")
            return nil
        }
        let (place, client, folder) = (found.place, found.client, found.facts)
        let home = app.machines.reached[server]?.home
        var facts = PlaceRemovalFacts(
            project: app.knownProject(at: root)?.name ?? root.lastPathComponent,
            machine: server,
            path: Self.shown(place.path, home: home)
        )
        facts.workspaces = folder.repository?.worktrees ?? 0
        facts.uncommitted = folder.repository?.uncommitted ?? 0
        facts.branchesOnlyHere = folder.repository?.branchesOnlyHere ?? []
        return RemoveFromMachineModel(facts: facts) { [weak app, weak self] in
            Task {
                do {
                    _ = try await app?.removePlace(place, on: client, fromProjectAt: root, shown: folder)
                } catch HostError.conflict {
                    // The folder changed since the card read it: the card shows what it holds now.
                    self?.removeFrom(projectAt: root, on: server)
                } catch {
                    Self.log.error("Remove from: \(String(describing: error), privacy: .private)")
                }
            }
        }
    }

    /// `path` as the user names it on the server: under its home with `~/`.
    static func shown(_ path: URL, home: URL?) -> String {
        let plain = path.path(percentEncoded: false)
        guard let home else { return plain }
        let prefix =
            home.path(percentEncoded: false).hasSuffix("/")
            ? home.path(percentEncoded: false) : home.path(percentEncoded: false) + "/"
        guard plain.hasPrefix(prefix) else { return plain }
        return "~/" + plain.dropFirst(prefix.count)
    }
}
