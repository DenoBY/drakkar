import DrakkarModel
import DrakkarProtocol
import DrakkarState
import DrakkarUI
import Foundation
import os

/// Add <project> to <server> over the hosts' `places.*`: a partial clone of origin on the server, a bundle from this
/// Mac, or a folder already there checked to be the project's; the project keeps the place once the server has it.
@MainActor
package final class PlaceAdder: PlaceAdding {
    /// The project on this Mac and the server it goes to.
    package struct Target {
        /// The project's root on this Mac.
        package var root: URL
        package var project: ProjectID
        /// The project's name as the user knows it.
        package var name: String
        /// The server's name and id.
        package var server: String
        package var hostId: HostID
        /// The server's host.
        package var client: HostClient
        /// This Mac's host, which packs the bundle.
        package var thisMac: HostClient

        package init(
            root: URL,
            project: ProjectID,
            name: String,
            server: String,
            hostId: HostID,
            client: HostClient,
            thisMac: HostClient
        ) {
            self.root = root
            self.project = project
            self.name = name
            self.server = server
            self.hostId = hostId
            self.client = client
            self.thisMac = thisMac
        }
    }

    /// The sheet it fills.
    package weak var model: AddToMachineModel?
    private let target: Target
    /// Keeps the place the server made.
    private let added: (ProjectPlace) -> Void
    private var run: Task<Void, Never>?
    private var check: Task<Void, Never>?
    /// The repository on this Mac, read once.
    private var source: PlaceRepository?
    /// The bundle's size as the send told it.
    private var packed: String?

    private static let log = Logger(subsystem: "dev.drakkar", category: "machines")

    /// - Parameters:
    ///   - target: The project and the server.
    ///   - added: Keeps the place the server made.
    package init(target: Target, added: @escaping (ProjectPlace) -> Void) {
        self.target = target
        self.added = added
    }

    /// The sheet of `target`, with this Mac's facts of the project read first; `nil` when this Mac's host cannot
    /// read them.
    ///
    /// - Parameters:
    ///   - target: The project and the server.
    ///   - added: Keeps the place the server made.
    /// - Returns: The sheet and the adder that fills it: whoever shows the sheet holds both.
    package static func sheet(for target: Target, added: @escaping (ProjectPlace) -> Void) async
        -> (AddToMachineModel, PlaceAdder)?
    {
        let mac = try? await HostPlaces(client: target.thisMac).info(target.root.path(percentEncoded: false))
        guard let mac, mac.exists else { return nil }
        let adder = PlaceAdder(target: target, added: added)
        adder.source = mac.repository
        let model = AddToMachineModel(
            project: target.name,
            machine: target.server,
            origin: mac.repository?.origin.map(shown(origin:)),
            path: "~/projects/\(target.root.lastPathComponent)",
            folderWithoutGit: mac.repository == nil ? homeRelative(target.root) : nil,
            adder: adder
        )
        adder.model = model
        return (model, adder)
    }

    // MARK: - PlaceAdding

    package func add(_ way: AddWay, at path: String) {
        run?.cancel()
        run = Task { [weak self] in
            guard let self else { return }
            switch way {
            case .clone: await clone(at: path)
            case .send: await send(to: path)
            case .folder: await adopt(path)
            }
        }
    }

    package func cancel() {
        run?.cancel()
        run = nil
    }

    package func chooseFolder() {
        // Open folder on a server, the picker over the server's folders, is not wired to the hosts yet.
        Self.log.notice("Choosing a folder on a server is not there yet")
    }

    package func check(folder: String) {
        check?.cancel()
        check = Task { [weak self] in
            guard let self else { return }
            let facts = try? await HostPlaces(client: target.client).info(folder)
            // Re-check after await: the path may have been typed on, or another way picked.
            guard !Task.isCancelled, let model, model.way == .folder, model.path == folder else { return }
            guard let repository = facts?.repository, let source, Self.isSame(repository, as: source) else {
                model.failed(.notThisRepository(folder: folder, origin: facts?.repository?.origin.map(Self.shown)))
                return
            }
            model.folderChecked(Self.found(repository, of: target.name, sharing: source))
        }
    }

    package func setUpGitAccess() {
        Self.log.notice("Set up git access from Add to is not there yet")
    }

    package func newWorkspace() {
        // New workspace on a server goes with the window's workspaces of every machine.
        Self.log.notice("New workspace on a server is not there yet")
    }

    package func initializeGit() {
        Self.log.notice("git init from Add to is not there yet")
    }

    // MARK: - The ways

    private func clone(at path: String) async {
        guard let origin = source?.origin else { return }
        let places = HostPlaces(client: target.client)
        do throws(HostError) {
            let place = try await places.clone(target.project, origin: origin, at: path) { share, line in
                Task { @MainActor [weak self] in
                    // A line that comes after the end is no news.
                    guard let model = self?.model, case .cloning = model.stage else { return }
                    model.cloned(share, line)
                }
            }
            await done(place, at: path)
        } catch {
            await failed(error, at: path)
        }
    }

    private func send(to path: String) async {
        let send = PlaceSend(from: target.thisMac, to: target.client)
        let root = target.root.path(percentEncoded: false)
        let origin = source?.origin
        do throws(PlaceSendFailure) {
            let place = try await send.run(root, as: target.project, to: path, origin: origin) { stage in
                Task { @MainActor [weak self] in self?.show(stage) }
            }
            await done(place, at: path)
        } catch {
            switch error {
            case .source(let error), .target(let error): await failed(error, at: path)
            }
        }
    }

    private func adopt(_ path: String) async {
        do throws(HostError) {
            let place = try await HostPlaces(client: target.client).open(target.project, at: path)
            await done(place, at: path)
        } catch {
            await failed(error, at: path)
        }
    }

    private func show(_ stage: PlaceSendStage) {
        guard let model, case .sending = model.stage else { return }
        switch stage {
        case .packing: model.sent(packed: nil, share: nil)
        case .sending(let sent, let total):
            let share = total == 0 ? 1 : Double(sent) / Double(total)
            packed = Self.size(Int64(clamping: total))
            model.sent(
                packed: packed,
                share: share,
                line: "\(Self.size(Int64(clamping: sent))) of \(Self.size(Int64(clamping: total)))"
            )
        case .cloning: model.sent(packed: packed ?? "", share: 1)
        }
    }

    private func done(_ place: HostPlace, at path: String) async {
        added(ProjectPlace(hostId: target.hostId, path: place.path))
        let facts = try? await HostPlaces(client: target.client).info(place.path.path(percentEncoded: false))
        let head = facts?.repository.map { repository in
            "\(repository.branch ?? "HEAD") at \(repository.head.map { String($0.prefix(7)) } ?? "no commit")"
        }
        model?.added(path: path, head: head ?? "")
    }

    private func failed(_ error: HostError, at path: String) async {
        guard let model else { return }
        if case .cancelled = error { return }
        switch error {
        case .place(.projectHasPlace(let existing)):
            // The server has the project already: the project takes that place.
            await done(HostPlace(project: target.project, path: existing), at: existing.path(percentEncoded: false))
        case .place(.folderTaken), .place(.invalidPath), .place(.placeOfAnother), .place(.notARepository):
            model.failed(.notThisRepository(folder: path, origin: nil))
        case .place(.originUnreachable(let message)):
            model.failed(.noOriginAccess(message))
        case .place(.noSpace):
            let facts = try? await HostPlaces(client: target.client).info(path)
            let parent = facts.map { $0.path.deletingLastPathComponent().path(percentEncoded: false) } ?? path
            model.failed(
                .noSpace(
                    free: facts?.freeBytes.map(Self.size) ?? "",
                    needed: Self.size(source?.objectBytes ?? 0),
                    in: parent
                )
            )
        default:
            // The sheet names a few problems; the rest come back to the choice, with the reason in the log.
            Self.log.error("Add to \(self.target.server, privacy: .public) failed: \(MachineWords.of(error))")
            model.failed(.noOriginAccess(MachineWords.of(error)))
        }
    }

    // MARK: - Words

    /// Whether the folder there is the project: a root commit in common, or the same origin.
    static func isSame(_ repository: PlaceRepository, as source: PlaceRepository) -> Bool {
        if !Set(repository.roots).isDisjoint(with: source.roots) { return true }
        guard let theirs = repository.origin, let ours = source.origin else { return false }
        return shown(origin: theirs) == shown(origin: ours)
    }

    /// What the check of a folder found: `drakkar: shares the first commit, origin github.com:DenoBY/drakkar · on
    /// main, clean`.
    static func found(_ repository: PlaceRepository, of project: String, sharing source: PlaceRepository) -> String {
        var text = project + ": "
        let origin = repository.origin.map(shown(origin:))
        if Set(repository.roots).isDisjoint(with: source.roots) {
            text += "the same origin \(origin ?? "")"
        } else {
            text += "shares the first commit" + (origin.map { ", origin \($0)" } ?? "")
        }
        let state =
            repository.uncommitted == 0
            ? "clean" : "\(repository.uncommitted) uncommitted change\(repository.uncommitted == 1 ? "" : "s")"
        text += " · on \(repository.branch ?? "a detached HEAD"), \(state)"
        return text
    }

    /// An origin as the sheets show it: `github.com:DenoBY/drakkar` of `git@github.com:DenoBY/drakkar.git` and of
    /// `https://github.com/DenoBY/drakkar`.
    static func shown(origin: String) -> String {
        guard let host = GitHostings.host(of: origin) else { return origin }
        var path: Substring
        if let scheme = origin.firstRange(of: "://") {
            let rest = origin[scheme.upperBound...]
            path = rest.firstIndex(of: "/").map { rest[rest.index(after: $0)...] } ?? ""
        } else {
            path = origin.firstIndex(of: ":").map { origin[origin.index(after: $0)...] } ?? ""
        }
        if path.hasSuffix("/") { path = path.dropLast() }
        if path.hasSuffix(".git") { path = path.dropLast(4) }
        return path.isEmpty ? host : "\(host):\(path)"
    }

    /// `~/Documents/notes` of a folder under the home.
    private static func homeRelative(_ folder: URL) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
        let path = folder.path(percentEncoded: false)
        let trimmed = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
        guard trimmed.hasPrefix(home) else { return trimmed }
        return "~/" + trimmed.dropFirst(home.hasSuffix("/") ? home.count : home.count + 1)
    }

    private static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
