import DrakkarModel
import DrakkarProtocol
import DrakkarState
import DrakkarUI
import Foundation
import os

/// The folders of a server for the picker of Open folder on a server: its `files.entries`, which of them are
/// repositories (`files.nestedRepositories`), which are places of projects this Mac knows.
@MainActor
final class RemoteFolders: RemoteFolderBrowsing {
    weak var model: RemoteFolderModel?
    private weak var app: AppStore?
    private weak var machines: ServerMachines?
    private var listing: Task<Void, Never>?
    private static let log = Logger(subsystem: "dev.drakkar", category: "machines")

    init(app: AppStore, machines: ServerMachines) {
        self.app = app
        self.machines = machines
    }

    func list(_ path: String, on machine: String) {
        listing?.cancel()
        guard let app, let link = app.machines.link(of: machine), let reach = app.machines.reached[machine] else {
            model?.listed(.denied("\(machine) does not answer."))
            return
        }
        let folder = Self.resolved(path, home: reach.home)
        let places = Self.places(on: reach.hostId, in: app)
        let files = HostProjectFiles(client: link.client)
        listing = Task { [weak self] in
            let listed: RemoteListing
            do {
                async let entries = files.entries(of: folder)
                async let repositories = files.nestedRepositories(in: folder)
                let git = Set(try await repositories.map { $0.lastPathComponent })
                let folders = try await entries.filter { $0.isFolder && !$0.isLoop && !$0.name.hasPrefix(".") }
                listed = .folders(
                    folders.map(\.name).sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map { name in
                        let full = Self.key(folder.appending(path: name, directoryHint: .isDirectory))
                        return RemoteFolder(name, isGit: git.contains(name), note: places[full].map { "\($0)'s place" })
                    }
                )
            } catch {
                listed = .denied(Self.reason(error))
            }
            // Re-check after await: another folder or machine may have been picked meanwhile.
            guard let self, !Task.isCancelled, let model = self.model, model.machine == machine, model.path == path
            else { return }
            model.listed(listed)
        }
    }

    // The picker of Add to only chooses: opening a folder as a project of its own is not shown yet.
    func open(_ path: String, on machine: String) {
        Self.log.notice("Open folder on a server: opening a folder as a project is not shown yet")
    }

    func addAsPlace(of project: String, _ path: String, on machine: String) {
        Self.log.notice("Open folder on a server: adding a place from the picker is not shown yet")
    }

    func reconnect(_ machine: String) {
        machines?.model.perform(.reconnect(machine))
    }

    /// `~/projects/` with the server's home for `~`; an absolute path as it is.
    static func resolved(_ path: String, home: URL) -> URL {
        let trimmed = path.trimmingCharacters(in: .whitespaces)
        if trimmed == "~" || trimmed.hasPrefix("~/") {
            let rest = trimmed.dropFirst(trimmed == "~" ? 1 : 2)
            return rest.isEmpty ? home : home.appending(path: String(rest), directoryHint: .isDirectory)
        }
        return URL(filePath: trimmed.isEmpty ? "/" : trimmed, directoryHint: .isDirectory)
    }

    /// The places of the projects this Mac knows on the machine `hostId`: their names by the normalized path.
    private static func places(on hostId: HostID, in app: AppStore) -> [String: String] {
        var names: [String: String] = [:]
        for project in app.knownProjects {
            for place in project.places where place.hostId == hostId {
                names[key(place.path)] = project.name
            }
        }
        return names
    }

    /// A path of the server to compare by: standardized, without a trailing `/`.
    ///
    /// The disk of this Mac is not asked: the path is the server's.
    private static func key(_ url: URL) -> String {
        var path = url.standardized.path(percentEncoded: false)
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }

    /// Why the server could not list the folder, in its words.
    private static func reason(_ error: any Error) -> String {
        if case HostError.files(.failed(let message)) = error { return message }
        if let failure = error as? ProjectFilesError, case .failed(let message) = failure { return message }
        return MachineWords.of(error)
    }
}
