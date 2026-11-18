import DrakkarModel
import DrakkarProtocol
import DrakkarState
import DrakkarUI
import Foundation

/// The folders of a server for the picker of Open folder on a server.
///
/// Its `files.entries`, which of them are repositories (`files.nestedRepositories`), which are places of projects this
/// Mac knows; for a picker of a file, its files and hidden entries too. Open opens the folder picked: the tab of the project it is a place of, a match box
/// for a folder with the origin of a project that has no place on the machine, else a project of its own there.
@MainActor
final class RemoteFolders: RemoteFolderBrowsing {
    weak var model: RemoteFolderModel?
    private weak var app: AppStore?
    private weak var machines: ServerMachines?
    /// Whether the files and the hidden entries are listed: a key file lives in `~/.ssh`.
    private let includesFiles: Bool
    private var listing: Task<Void, Never>?
    private var looking: Task<Void, Never>?
    /// Waits for the machine listed to answer: a picker opened before it does lists once it does.
    private let answers: ServerAnswerWait
    private static let log = DrakkarLog(.machines)

    init(app: AppStore, machines: ServerMachines, includesFiles: Bool = false) {
        self.app = app
        self.machines = machines
        self.includesFiles = includesFiles
        answers = ServerAnswerWait(store: app.machines, machines: machines)
    }

    func list(_ path: String, on machine: String) {
        listing?.cancel()
        follow(path, on: machine, afterChange: false)
    }

    /// Lists `path` once `machine` answers, saying meanwhile that it is being connected or why it can't be reached.
    private func follow(_ path: String, on machine: String, afterChange: Bool) {
        answers.follow(machine, afterChange: afterChange) { [weak self] answer in
            guard let self else { return }
            // Re-check: another folder or machine may have been picked meanwhile.
            guard let model, model.machine == machine, model.path == path else {
                answers.cancel()
                return
            }
            switch answer {
            case .connecting: model.listed(.connecting)
            case .unreachable(let reason): model.listed(.unreachable(reason))
            case .reached(let reach):
                model.listed(.loading)
                read(path, on: machine, reach: reach)
            }
        }
    }

    /// Lists `path` of `machine`, which answers.
    private func read(_ path: String, on machine: String, reach: ServerReach) {
        guard let app, let link = app.machines.link(of: machine) else {
            model?.listed(.connecting)
            follow(path, on: machine, afterChange: true)
            return
        }
        let folder = Self.resolved(path, home: reach.home)
        let places = Self.places(on: reach.hostId, in: app)
        let files = HostProjectFiles(client: link.client)
        let includesFiles = includesFiles
        listing = Task { [weak self] in
            let listed: RemoteListing?
            var unanswered = false
            do {
                async let entries = files.entries(of: folder)
                async let repositories = files.nestedRepositories(in: folder)
                let git = Set(try await repositories.map { $0.lastPathComponent })
                let shown = try await entries.filter { entry in
                    !entry.isLoop && (includesFiles || (entry.isFolder && !entry.name.hasPrefix(".")))
                }
                let byName = { (first: String, second: String) in
                    first.localizedStandardCompare(second) == .orderedAscending
                }
                let folders = shown.filter(\.isFolder).map(\.name).sorted(by: byName).map { name in
                    let full = Self.key(folder.appending(path: name, directoryHint: .isDirectory))
                    return RemoteFolder(name, isGit: git.contains(name), note: places[full])
                }
                // The files after the folders: a key is picked among them.
                let plain = shown.filter { !$0.isFolder }.map(\.name).sorted(by: byName).map {
                    RemoteFolder($0, isFile: true)
                }
                listed = .folders(folders + plain)
            } catch {
                unanswered = Self.isUnanswered(error)
                listed = Self.isNotFound(error) || unanswered ? nil : .denied(Self.reason(error))
            }
            // Re-check after await: another folder or machine may have been picked meanwhile.
            guard let self, !Task.isCancelled, let model = self.model, model.machine == machine, model.path == path
            else { return }
            if unanswered {
                // The connection went while it read: the folder is read again once the machine answers again.
                model.listed(.connecting)
                follow(path, on: machine, afterChange: true)
            } else if let listed {
                model.listed(listed)
            } else {
                model.notFound()
            }
        }
    }

    func home(of machine: String) -> String? {
        app?.machines.reached[machine]?.home.path(percentEncoded: false)
    }

    func inspect(_ path: String, on machine: String) {
        looking?.cancel()
        guard let app, let reach = app.machines.reached[machine], let link = app.machines.link(of: machine) else {
            return
        }
        let folder = Self.resolved(path, home: reach.home)
        looking = Task { [weak self] in
            // Only a hint: a folder its server does not tell of gets no box, and Open asks again.
            let facts = try? await HostPlaces(client: link.client).info(folder.path(percentEncoded: false))
            // A folder already a place opens its project: no box.
            guard !Task.isCancelled, facts?.project == nil, Self.place(at: folder, on: reach.hostId, in: app) == nil,
                let origin = facts?.repository?.origin
            else { return }
            let match = await Self.match(origin, on: reach.hostId, in: app)
            // Re-check after await: another folder may have been lit meanwhile.
            guard let self, !Task.isCancelled, let model = self.model, model.machine == machine,
                model.target == path, match != nil
            else { return }
            model.matched(match)
        }
    }

    func open(_ path: String, on machine: String, separately: Bool) {
        guard let app, let reach = app.machines.reached[machine], let link = app.machines.link(of: machine) else {
            model?.refused("\(machine) does not answer.")
            return
        }
        looking?.cancel()
        let folder = Self.resolved(path, home: reach.home)
        let host = reach.hostId
        Task { [weak self] in
            let places = HostPlaces(client: link.client)
            let facts: PlaceFacts
            do {
                facts = try await places.info(folder.path(percentEncoded: false))
            } catch {
                // Without the server's word the folder could open with an id its server does not keep.
                self?.model?.refused("Can't read \(path): \(Self.reason(error))")
                return
            }
            // Re-check after await: the card may have gone.
            guard let self, let model = self.model else { return }
            if let root = Self.place(at: folder, on: host, in: app)
                ?? facts.project.flatMap({ id in
                    app.knownProjects.first { $0.projectId == id }?.root
                })
            {
                await Self.show(root, on: host, in: app)
                model.opened()
                return
            }
            if !separately, let origin = facts.repository?.origin,
                let match = await Self.match(origin, on: host, in: app)
            {
                model.matched(match)
                return
            }
            if let refusal = Self.taken(folder, on: host, in: app) {
                model.refused(refusal)
                return
            }
            // The server keeps the folder as the place of its project, so its agents and other clients know it.
            let id = facts.project ?? ProjectID()
            if facts.repository != nil {
                do {
                    _ = try await places.open(id, at: folder.path(percentEncoded: false))
                } catch {
                    Self.log.error("A server did not keep an opened folder as a place", error: error)
                }
            }
            switch app.openOnServer(folder, on: host, project: id) {
            case .success: model.opened()
            case .failure(let refusal): model.refused(Self.words(of: refusal, folder: path))
            }
        }
    }

    func addAsPlace(of match: OriginMatch, _ path: String, on machine: String) {
        guard let app, let reach = app.machines.reached[machine], let link = app.machines.link(of: machine),
            let root = match.root, let known = app.knownProject(at: root)
        else {
            model?.refused("\(machine) does not answer.")
            return
        }
        let folder = Self.resolved(path, home: reach.home)
        let host = reach.hostId
        Task { [weak self] in
            do {
                let place = try await HostPlaces(client: link.client).open(
                    known.projectId,
                    at: folder.path(percentEncoded: false)
                )
                app.addPlace(ProjectPlace(hostId: host, path: place.path), toProjectAt: known.root)
                await Self.show(known.root, on: host, in: app)
                self?.model?.opened()
            } catch {
                self?.model?.refused("Couldn't add \(path) to \(match.project): \(MachineWords.of(error))")
            }
        }
    }

    func reconnect(_ machine: String) {
        guard let machines else { return }
        Task { [weak self] in
            let connected = await machines.tryAgain(machine)
            // Re-check after await: the picker may have gone elsewhere, or been closed.
            guard !connected, let self, let model, model.machine == machine, model.listing == .connecting else {
                return
            }
            // The attempt ended without the server, maybe leaving its status as it was: why, read afresh.
            follow(model.path, on: machine, afterChange: false)
        }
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

    /// What the picker says of the folders of the machine `hostId` that are projects this Mac knows, by the
    /// normalized path: `open` for a project that lives only there and is open, else `<project>'s place`.
    private static func places(on hostId: HostID, in app: AppStore) -> [String: String] {
        var notes: [String: String] = [:]
        for project in app.knownProjects {
            for place in project.allPlaces(thisMac: app.machines.thisMac.id) where place.hostId == hostId {
                let open = project.livesOnServers && place.path == project.root && app.project(at: project.root) != nil
                notes[key(place.path)] = open ? "open" : "\(project.name)'s place"
            }
        }
        return notes
    }

    /// The root of the project whose place on the machine `hostId` is `folder`, as this Mac knows it.
    private static func place(at folder: URL, on hostId: HostID, in app: AppStore) -> URL? {
        let wanted = key(folder)
        return app.knownProjects.first { project in
            project.allPlaces(thisMac: app.machines.thisMac.id).contains {
                $0.hostId == hostId && key($0.path) == wanted
            }
        }?.root
    }

    /// Opens the project rooted at `root` and shows its place on the machine `hostId` in its tab.
    private static func show(_ root: URL, on hostId: HostID, in app: AppStore) async {
        let tab: ProjectStore
        if app.serverOnlyHost(ofProjectAt: root) != nil {
            guard case .success(let store) = app.openListedOnServer(root) else { return }
            tab = store
        } else {
            guard let store = await app.open(root) else { return }
            tab = store
        }
        app.select(tab)
        if let place = tab.placeStore(on: hostId) { tab.showPlace(place) }
    }

    /// The project with the origin `origin` and no place on the machine `hostId`: one tab could show both; `nil`
    /// without one.
    private static func match(_ origin: String, on hostId: HostID, in app: AppStore) async -> OriginMatch? {
        let wanted = PlaceAdder.shown(origin: origin)
        let thisMac = app.machines.thisMac.id
        for project in app.knownProjects where project.place(on: hostId, thisMac: thisMac) == nil {
            let theirs: String?
            if let server = project.rootHost {
                // A project that lives only on a server tells its origin while that server answers.
                guard let name = app.machines.serverName(of: server), let link = app.machines.link(of: name),
                    app.machines.reached[name] != nil
                else { continue }
                theirs = try? await HostPlaces(client: link.client).info(project.root.path(percentEncoded: false))
                    .repository?.origin
            } else {
                theirs = await app.origin(ofProjectAt: project.root)
            }
            guard let theirs, PlaceAdder.shown(origin: theirs) == wanted else { continue }
            let machine = project.rootHost.flatMap(app.machines.serverName(of:)) ?? "This Mac"
            return OriginMatch(project: project.name, origin: wanted, machine: machine, root: project.root)
        }
        return nil
    }

    /// Why `folder` of the machine `hostId` cannot be a project of its own: its path is the root of another project.
    private static func taken(_ folder: URL, on hostId: HostID, in app: AppStore) -> String? {
        guard let known = app.knownProject(at: folder), known.rootHost != hostId else { return nil }
        return words(of: .taken(project: known.name), folder: folder.path(percentEncoded: false))
    }

    /// Why a folder did not open, as the picker says it.
    private static func words(of refusal: ServerFolderRefusal, folder: String) -> String {
        switch refusal {
        case .taken(let project): "\(folder) is already the folder of \(project)"
        case .notReached(let server): "\(server) does not answer."
        case .beingErased(let project, let server?): "\(project) is being deleted on \(server)."
        case .beingErased(let project, nil): "\(project) is being moved to the Trash."
        }
    }

    /// A path of the server to compare by: standardized, without a trailing `/`.
    ///
    /// The disk of this Mac is not asked: the path is the server's.
    private static func key(_ url: URL) -> String {
        var path = url.standardized.path(percentEncoded: false)
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }

    /// Whether the call went unanswered: the connection is gone, or went before the answer came.
    static func isUnanswered(_ error: any Error) -> Bool {
        switch error as? HostError {
        case .offline?, .outcomeUnknown?, .cancelled?: true
        default: false
        }
    }

    /// Whether the host found nothing at the folder asked for.
    private static func isNotFound(_ error: any Error) -> Bool {
        if case HostError.files(.notFound) = error { return true }
        if case ProjectFilesError.notFound = error { return true }
        return false
    }

    /// Why the server could not list the folder, as a sentence.
    private static func reason(_ error: any Error) -> String {
        let failure: ProjectFilesError? =
            if case HostError.files(let failure) = error { failure } else { error as? ProjectFilesError }
        switch failure {
        case .permissionDenied: return "Permission denied. Drakkar works as the ssh user; pick a folder it owns."
        case .failed(let message): return message.hasSuffix(".") ? message : message + "."
        default: return MachineWords.of(error)
        }
    }
}
