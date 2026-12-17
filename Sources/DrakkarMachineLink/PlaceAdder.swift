import DrakkarModel
import DrakkarProtocol
import DrakkarState
import DrakkarUI
import Foundation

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

    /// What the sheet's other buttons open in the window, for the project and the server of the sheet.
    package struct Actions {
        /// Set up git access…: where the server's key for its hostings is.
        package let setUpGitAccess: () -> Void
        /// git init…: a repository of the project's folder on this Mac.
        package let initializeGit: () -> Void
        /// Choose…: the picker of the server's folders, which fills the Folder field.
        package let chooseFolder: () -> Void

        package init(
            setUpGitAccess: @escaping () -> Void,
            initializeGit: @escaping () -> Void,
            chooseFolder: @escaping () -> Void
        ) {
            self.setUpGitAccess = setUpGitAccess
            self.initializeGit = initializeGit
            self.chooseFolder = chooseFolder
        }
    }

    /// The sheet it fills.
    package weak var model: AddToMachineModel?
    /// What the sheet's other buttons open.
    private let actions: Actions
    private let target: Target
    /// Keeps the place the server made.
    private let added: (ProjectPlace) -> Void
    private var run: Task<Void, Never>?
    private var check: Task<Void, Never>?
    /// Waits for the server to answer: a folder typed before it does is checked once it does.
    private let answers: ServerAnswerWait
    /// The repository on this Mac, read once.
    private var source: PlaceRepository?
    /// The bundle's size as the send told it.
    private var packed: String?
    /// When the bytes began to go, for the speed of the send.
    private var sendingSince: ContinuousClock.Instant?
    /// Shows the add while it runs, with the sheet closed too.
    private let activities: ActivityCenter?
    /// The add under way as the corner of the status bar shows it.
    private var activity: ActivityHandle?

    private static let log = DrakkarLog(.machines)

    /// - Parameters:
    ///   - target: The project and the server.
    ///   - answers: Waits for the server to answer.
    ///   - actions: What the sheet's other buttons open.
    ///   - activities: Shows the send while it runs; `nil` shows none.
    ///   - added: Keeps the place the server made.
    init(
        target: Target,
        answers: ServerAnswerWait,
        actions: Actions,
        activities: ActivityCenter?,
        added: @escaping (ProjectPlace) -> Void
    ) {
        self.target = target
        self.answers = answers
        self.actions = actions
        self.activities = activities
        self.added = added
    }

    /// The sheet of `target`, with this Mac's facts of the project read first; `nil` when this Mac's host cannot
    /// read them.
    ///
    /// - Parameters:
    ///   - target: The project and the server.
    ///   - answers: Waits for the server to answer.
    ///   - actions: What the sheet's other buttons open.
    ///   - activities: Shows the send while it runs; `nil` shows none.
    ///   - added: Keeps the place the server made.
    /// - Returns: The sheet and the adder that fills it: whoever shows the sheet holds both.
    static func sheet(
        for target: Target,
        answers: ServerAnswerWait,
        actions: Actions,
        activities: ActivityCenter?,
        added: @escaping (ProjectPlace) -> Void
    ) async -> (AddToMachineModel, PlaceAdder)? {
        let mac = try? await HostPlaces(client: target.thisMac).info(target.root.path(percentEncoded: false))
        guard let mac, mac.exists else { return nil }
        let adder = PlaceAdder(
            target: target,
            answers: answers,
            actions: actions,
            activities: activities,
            added: added
        )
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
        activity?.end()
        let server = target.server
        let stop = { [weak self] in
            guard let self else { return }
            if let model { model.cancel() } else { cancel() }
        }
        let activity = activities?.begin(
            "Adding \(target.name) to \(server)",
            on: .server(server),
            place: target.name,
            by: .user,
            afterQuit: .startsOver,
            cancel: ActivityCancel(
                title: "Add to \(server) cancelled",
                detail: "Nothing was left on \(server).",
                run: stop
            )
        )
        self.activity = activity
        run = Task { [weak self] in
            defer { activity?.end() }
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
        actions.chooseFolder()
    }

    package func check(folder: String) {
        check?.cancel()
        follow(folder, afterChange: false)
    }

    /// Checks `folder` once the server answers, saying meanwhile that it is being connected or why it can't be reached.
    private func follow(_ folder: String, afterChange: Bool) {
        answers.follow(target.server, afterChange: afterChange) { [weak self] answer in
            guard let self else { return }
            // Re-check: the path may have been typed on, or another way picked.
            guard let model, model.way == .folder, model.path == folder else {
                answers.cancel()
                return
            }
            switch answer {
            case .connecting: model.checkWaits()
            case .unreachable(let reason): model.failed(.unreachable(reason))
            case .reached: read(folder)
            }
        }
    }

    /// Checks `folder` on the server, which answers.
    private func read(_ folder: String) {
        check = Task { [weak self] in
            guard let self else { return }
            let facts: Result<PlaceFacts, HostError>
            do throws(HostError) {
                facts = .success(try await HostPlaces(client: target.client).info(folder))
            } catch {
                facts = .failure(error)
            }
            // Re-check after await: the path may have been typed on, or another way picked.
            guard !Task.isCancelled, let model, model.way == .folder, model.path == folder else { return }
            switch Self.checked(facts, folder: folder, project: target.name, source: source) {
            case .found(let found): model.folderChecked(found)
            case .problem(let problem): model.failed(problem)
            case .unanswered:
                // The connection went while it asked: the folder is checked again once the server answers again.
                model.checkWaits()
                follow(folder, afterChange: true)
            }
        }
    }

    package func setUpGitAccess() {
        actions.setUpGitAccess()
    }

    package func initializeGit() {
        model?.onClose()
        actions.initializeGit()
    }

    // MARK: - The ways

    private func clone(at path: String) async {
        guard let origin = source?.origin else { return }
        let places = HostPlaces(client: target.client)
        do throws(HostError) {
            let place = try await places.clone(target.project, origin: origin, at: path) { [weak self] share, line in
                Task { @MainActor in
                    // A line that comes after the end is no news.
                    guard let self, let model = self.model, case .cloning = model.stage else { return }
                    model.cloned(share, line)
                    self.activity?.update { activity in
                        activity.progress = .share(share)
                        activity.detail = line
                    }
                }
            }
            await done(place, at: path)
        } catch {
            await failed(error, at: path, by: .clone)
        }
    }

    private func send(to path: String) async {
        let send = PlaceSend(from: target.thisMac, to: target.client)
        let root = target.root.path(percentEncoded: false)
        let origin = source?.origin
        do throws(PlaceSendFailure) {
            let place = try await send.run(root, as: target.project, to: path, origin: origin) { [weak self] stage in
                Task { @MainActor in self?.show(stage) }
            }
            await done(place, at: path)
        } catch {
            switch error {
            case .source(let error), .target(let error): await failed(error, at: path, by: .send)
            }
        }
    }

    private func adopt(_ path: String) async {
        do throws(HostError) {
            let place = try await HostPlaces(client: target.client).open(target.project, at: path)
            await done(place, at: path)
        } catch {
            await failed(error, at: path, by: .folder)
        }
    }

    private func show(_ stage: PlaceSendStage) {
        guard let model, case .sending = model.stage else { return }
        switch stage {
        case .packing:
            model.sent(packed: nil, share: nil)
            activity?.update { $0.detail = "packing" }
        case .sending(let sent, let total):
            let share = total == 0 ? 1 : Double(sent) / Double(total)
            packed = Self.size(Int64(clamping: total))
            let since = sendingSince ?? ContinuousClock.now
            sendingSince = since
            let elapsed = (ContinuousClock.now - since).components
            let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
            let rate = seconds > 0.5 ? Int64(Double(sent) / seconds) : nil
            let line = Self.sendLine(sent: sent, total: total, perSecond: rate)
            model.sent(packed: packed, share: share, line: line)
            activity?.update { activity in
                activity.progress = .share(share)
                activity.detail = line
            }
        case .cloning:
            model.sent(packed: packed ?? "", share: 1)
            activity?.update { activity in
                activity.progress = nil
                activity.detail = "cloning from the bundle"
            }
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

    private func failed(_ error: HostError, at path: String, by way: AddWay) async {
        guard let model else { return }
        if case .cancelled = error { return }
        if case .place(let refusal) = error, let problem = Self.problem(of: refusal, at: path, by: way) {
            model.failed(problem)
            return
        }
        switch error {
        case .place(.projectHasPlace(let existing)):
            // The server has the project already: the project takes that place.
            await done(HostPlace(project: target.project, path: existing), at: existing.path(percentEncoded: false))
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
            Self.log.error("Add to a server failed", error: error, context: self.target.server)
            model.failed(.failed(ErrorText.of(error)))
        }
    }

    // MARK: - Words

    /// What the sheet says of a refusal of the server to add the place at `path` by `way`; `nil` for one it says
    /// otherwise.
    private static func problem(of refusal: PlaceRefusal, at path: String, by way: AddWay) -> AddProblem? {
        switch refusal {
        case .folderTaken where way != .folder:
            // The host refuses before git runs, in the words git has for it.
            .failed("fatal: destination path '\(path)' already exists and is not an empty directory.")
        case .failed(let words): .failed(words)
        case .notARepository: .notARepository(path)
        case .invalidPath: .invalidPath(path)
        case .folderTaken, .placeOfAnother: .notThisRepository(folder: path, origin: nil)
        case .originUnreachable(let message): .noOriginAccess(message)
        default: nil
        }
    }

    /// What the check of a folder found.
    enum FolderCheck: Equatable {
        /// The folder is the project: what it shares and where it is.
        case found(String)
        /// It is not, or can't be checked: why.
        case problem(AddProblem)
        /// The server did not answer: the folder is checked again once it does.
        case unanswered
    }

    /// What the server's facts of `folder` say of it as a place of `project`, whose repository on this Mac is `source`.
    static func checked(
        _ facts: Result<PlaceFacts, HostError>,
        folder: String,
        project: String,
        source: PlaceRepository?
    ) -> FolderCheck {
        let found: PlaceFacts
        switch facts {
        case .success(let facts): found = facts
        case .failure(.place(.invalidPath)): return .problem(.invalidPath(folder))
        case .failure(let error):
            return RemoteFolders.isUnanswered(error) ? .unanswered : .problem(.failed(ErrorText.of(error)))
        }
        guard found.exists else { return .problem(.missingFolder(folder)) }
        guard let repository = found.repository else { return .problem(.notARepository(folder)) }
        guard let source, isSame(repository, as: source) else {
            return .problem(.notThisRepository(folder: folder, origin: repository.origin.map(shown(origin:))))
        }
        return .found(Self.found(repository, of: project, sharing: source))
    }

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

    /// The send's line: `129 of 212 MB · 8.3 MB/s`, the speed once it is known.
    static func sendLine(sent: UInt64, total: UInt64, perSecond: Int64?) -> String {
        let unit: ByteCountFormatter.Units =
            total >= 1_000_000_000 ? .useGB : total >= 1_000_000 ? .useMB : total >= 1_000 ? .useKB : .useBytes
        let number = ByteCountFormatter()
        number.allowedUnits = unit
        number.countStyle = .file
        number.allowsNonnumericFormatting = false
        number.includesUnit = false
        let whole = ByteCountFormatter()
        whole.allowedUnits = unit
        whole.countStyle = .file
        whole.allowsNonnumericFormatting = false
        let line =
            "\(number.string(fromByteCount: Int64(clamping: sent))) of "
            + whole.string(fromByteCount: Int64(clamping: total))
        return perSecond.map { "\(line) · \(size($0))/s" } ?? line
    }

    private static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
