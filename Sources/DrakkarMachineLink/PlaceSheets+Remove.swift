import DrakkarModel
import DrakkarProtocol
import DrakkarState
import DrakkarUI
import Foundation

/// Remove <project> from <server> as the window shows it: the card with what the place's folder would lose, as the
/// server tells it, and the removal into the server's Trash.
extension PlaceSheets {
    /// Shows Remove <project> from <server> for the project at `root` on this Mac.
    ///
    /// - Parameters:
    ///   - root: The project's root on this Mac.
    ///   - server: The server's name.
    ///   - window: Where the notice with Undo shows: the project's window when `nil`.
    package func removeFrom(projectAt root: URL, on server: String, noticeIn window: NoticeWindow? = nil) {
        // The root of a project that lives only on servers stays: the project is that folder.
        if let host = app?.serverOnlyHost(ofProjectAt: root), app?.machines.serverName(of: host) == server {
            Self.log.notice("Remove from: the root of a project that lives only on a server stays")
            return
        }
        // The notice shows where the user asked: Settings, Welcome, else the project's window.
        let window = window ?? frontNoticeWindow()
        Task { [weak self] in
            guard let model = await self?.removalModel(ofProjectAt: root, on: server, noticeIn: window) else { return }
            self?.machines?.kit.show(MachineSheets.card(of: model))
        }
    }

    /// The card's model for the place of the project at `root` on `server`; `nil` when the server has not answered or
    /// keeps no place of it, which is logged.
    package func removalModel(
        ofProjectAt root: URL,
        on server: String,
        noticeIn window: NoticeWindow? = nil
    ) async -> RemoveFromMachineModel? {
        guard let app, let found = await app.placeRemovalFacts(ofProjectAt: root, on: server) else {
            Self.log.error("Remove from: \(server, privacy: .private) did not tell what its place holds")
            return nil
        }
        let (place, client) = (found.place, found.client)
        // What the card shows, which Remove checks the folder against: read again when the folder changed.
        let shown = ShownFolder(facts: found.facts)
        return RemoveFromMachineModel(
            facts: removalFacts(of: found, root: root, on: server),
            tabsOpen: app.hasTabsOpen(on: place)
        ) { [weak app, weak self] model in
            Task {
                guard let app else { return }
                do {
                    _ = try await app.removePlace(
                        place,
                        on: client,
                        fromProjectAt: root,
                        shown: shown.facts,
                        noticeIn: window
                    )
                    model.removed()
                } catch HostError.conflict {
                    // The folder changed since the card read it: the card shows what it holds now.
                    guard let again = await app.placeRemovalFacts(ofProjectAt: root, on: server), let self else {
                        model.failed()
                        return
                    }
                    shown.facts = again.facts
                    model.changed(to: self.removalFacts(of: again, root: root, on: server))
                } catch HostError.busy(.agentRunning) {
                    model.refusedForTabs()
                } catch {
                    Self.log.error("Remove from: \(String(describing: error), privacy: .private)")
                    model.failed()
                }
            }
        }
    }

    /// What the card says goes with the place `found` names.
    private func removalFacts(of found: PlaceToRemove, root: URL, on server: String) -> PlaceRemovalFacts {
        let home = app?.machines.reached[server]?.home
        var facts = PlaceRemovalFacts(
            project: app?.knownProject(at: root)?.name ?? root.lastPathComponent,
            machine: server,
            path: Self.shown(found.place.path, home: home)
        )
        facts.workspaces = found.facts.repository?.worktrees ?? 0
        facts.uncommitted = found.facts.repository?.uncommitted ?? 0
        facts.branchesOnlyHere = found.facts.repository?.branchesOnlyHere ?? []
        return facts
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

/// What the Remove card last showed of a place's folder, which Remove checks the folder against.
@MainActor
private final class ShownFolder {
    var facts: PlaceFacts

    init(facts: PlaceFacts) {
        self.facts = facts
    }
}
