import DrakkarLocalFiles
import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

/// The places of projects on the host's machine: which main checkout is which project's, what a folder holds, and how a
/// place comes — a partial clone of origin, a bundle from another machine, a folder already there — and goes.
///
/// The list is `places.json` in the host's data folder, in memory for a host without one. A place taken away is held
/// aside next to where it was, under a hidden name, until the client lets it go or puts it back.
package actor PlaceKeeper {
    private let git: CLIGitClient
    private let platform: any HostPlatform
    /// The user's home on the machine, where a path with `~/` starts.
    private let home: URL
    private let file: URL?
    private let bundles: URL
    /// What git runs with to reach an origin: on a server, its own key and no prompt.
    private let remoteEnvironment: @Sendable () async -> [String: String]
    private var book: PlaceBookFile?
    /// The file is one this host must not write: of a newer Drakkar, or not readable and not set aside.
    private var keepsFile = false
    /// The clones and receipts under way, by the folder they make: one at a time each, stopped by ``cancel(_:)``.
    private var making: [String: Making] = [:]

    /// A clone or receipt under way, and the hidden folder it makes the repository in.
    private struct Making {
        let task: Task<Void, any Error>
        let draft: URL
    }

    /// What starts the hidden folder of a making, followed by a lowercased UUID.
    static let draftPrefix = ".drakkar-making-"

    /// The file of the list in the host's data folder.
    static let fileName = "places.json"
    /// The folder of the bundles a host packed for another machine, in its data folder.
    static let bundlesFolderName = "place-bundles"

    /// - Parameters:
    ///   - git: Runs git on the machine.
    ///   - platform: The machine.
    ///   - home: The user's home on the machine.
    ///   - folder: The host's data folder; `nil` keeps the list in memory and the bundles in a temporary folder.
    ///   - remoteEnvironment: What git runs with to reach an origin.
    init(
        git: CLIGitClient,
        platform: any HostPlatform,
        home: URL,
        folder: URL?,
        remoteEnvironment: @escaping @Sendable () async -> [String: String]
    ) {
        self.git = git
        self.platform = platform
        self.home = home
        file = folder?.appending(path: Self.fileName, directoryHint: .notDirectory)
        bundles =
            folder?.appending(path: Self.bundlesFolderName, directoryHint: .isDirectory)
            ?? FileManager.default.temporaryDirectory.appending(
                path: "drakkar-place-bundles-\(UUID().uuidString.lowercased())",
                directoryHint: .isDirectory
            )
        self.remoteEnvironment = remoteEnvironment
        // A bundle outlives only the send it was packed for: what an earlier run of the host left is no one's.
        try? FileManager.default.removeItem(at: bundles)
    }

    // MARK: - The list

    /// The places the host keeps.
    func list() -> [HostPlace] {
        loaded().places
    }

    /// Takes the repository already at `path` as the place of `project`.
    ///
    /// - Throws: `PlaceRefusal` when the folder holds no repository, is another project's place, or the project has a
    ///   place elsewhere on the machine.
    func adopt(_ project: ProjectID, at text: String) async throws -> HostPlace {
        let path = try resolve(text)
        guard let top = try? await git.repositoryRoot(containing: path), Self.key(top) == Self.key(path) else {
            throw PlaceRefusal.notARepository
        }
        let place = HostPlace(project: project, path: path)
        try keep(place)
        return place
    }

    /// What the folder at `path` holds.
    func info(_ text: String) async throws -> PlaceFacts {
        let path = try resolve(text)
        let exists = FileManager.default.fileExists(atPath: path.path(percentEncoded: false))
        var facts = PlaceFacts(
            path: path,
            exists: exists,
            project: loaded().places.first { Self.key($0.path) == Self.key(path) }?.project,
            freeBytes: WorkspaceMover.freeBytes(at: path)
        )
        guard exists, let top = try? await git.repositoryRoot(containing: path), Self.key(top) == Self.key(path)
        else { return facts }
        facts.repository = await repository(at: path)
        return facts
    }

    private func repository(at path: URL) async -> PlaceRepository {
        let origin = try? await git.git(["config", "--get", "remote.origin.url"], in: path, accepting: [0, 1])
        let roots = try? await git.git(["rev-list", "--max-parents=0", "HEAD"], in: path, accepting: [0, 128])
        let branch = try? await git.git(["symbolic-ref", "--quiet", "--short", "HEAD"], in: path, accepting: [0, 1])
        let head = try? await git.git(["rev-parse", "--verify", "--quiet", "HEAD"], in: path, accepting: [0, 1])
        let status = try? await git.git(["status", "--porcelain", "--untracked-files=all"], in: path)
        let worktrees = try? await git.git(["worktree", "list", "--porcelain"], in: path)
        let objects = try? await git.git(["count-objects", "-v"], in: path)
        return PlaceRepository(
            origin: origin.map(Self.text).flatMap { $0.isEmpty ? nil : $0 },
            roots: roots.map { Self.lines($0.stdoutText) } ?? [],
            branch: branch.map(Self.text).flatMap { $0.isEmpty ? nil : $0 },
            head: head.map(Self.text).flatMap { $0.isEmpty ? nil : $0 },
            uncommitted: status.map { Self.lines($0.stdoutText).count } ?? 0,
            branchesOnlyHere: await branchesOnlyHere(in: path),
            // `worktree <path>` starts each entry; the first is the checkout itself.
            worktrees: max(0, (worktrees.map { PlaceGitOutput.worktreeCount(ofPorcelain: $0.stdoutText) } ?? 1) - 1),
            objectBytes: objects.map { PlaceGitOutput.objectBytes(ofCounts: $0.stdoutText) } ?? 0
        )
    }

    /// The local branches with commits that no remote-tracking branch has.
    private func branchesOnlyHere(in path: URL) async -> [String] {
        guard let refs = try? await git.git(["for-each-ref", "--format=%(refname:short)", "refs/heads/"], in: path)
        else { return [] }
        var only: [String] = []
        for branch in Self.lines(refs.stdoutText).prefix(Self.branchesChecked) {
            let count = try? await git.git(
                ["rev-list", "--count", "refs/heads/\(branch)", "--not", "--remotes"],
                in: path
            )
            if let count, (Int(Self.text(count)) ?? 0) > 0 { only.append(branch) }
        }
        return only
    }

    /// The most branches a check of what removing a place loses reads.
    static let branchesChecked = 500

    // MARK: - Clone

    /// Clones `origin` partially into `path` as the place of `project`, telling git's progress on `stream`; the last
    /// line is the place or why it is not there, and nothing of a failed clone stays.
    func clone(_ project: ProjectID, origin: String, at text: String, stream: LiveStream) async {
        await make(text, for: project, telling: stream) { draft in
            try await self.runClone(origin: origin, into: draft, stream: stream)
        }
    }

    /// Stops the clone or receipt making the folder at `path`; what it made goes.
    func cancel(_ text: String) {
        guard let path = try? resolve(text) else { return }
        making[Self.key(path)]?.task.cancel()
    }

    /// Makes the place at the path `text` names, one making at a time in a folder, and tells on `stream` how it ended.
    ///
    /// `work` makes the repository in a hidden folder beside the path, which only then takes the path: what comes to
    /// the path meanwhile is never the making's to take away.
    private func make(
        _ text: String,
        for project: ProjectID,
        telling stream: LiveStream,
        by work: @escaping @Sendable (URL) async throws -> Void
    ) async {
        let line: PlaceLine
        do {
            let path = try resolve(text)
            let before = try claim(path, for: project)
            let draft = path.deletingLastPathComponent()
                .appending(path: Self.draftPrefix + UUID().uuidString.lowercased(), directoryHint: .isDirectory)
            try note(draft)
            let run = Task { try await work(draft) }
            making[Self.key(path)] = Making(task: run, draft: draft)
            defer { making[Self.key(path)] = nil }
            do {
                try await withTaskCancellationHandler {
                    try await run.value
                } onCancel: {
                    run.cancel()
                }
                line = .done(try settle(draft, at: path, for: project, before: before))
            } catch {
                try? FileManager.default.removeItem(at: draft)
                forget(draft)
                throw error
            }
        } catch {
            line = .failed(Self.hostError(error))
        }
        try? await Self.write(line, to: stream)
        stream.finish()
    }

    private func runClone(origin: String, into draft: URL, stream: LiveStream) async throws {
        guard GitRemoteAddress.isRemote(origin) else { throw PlaceRefusal.invalidOrigin }
        let parent = draft.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        var environment = await remoteEnvironment()
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["LC_ALL"] = "C"
        let arguments =
            Self.networkOnly
            + ["clone", "--progress", "--filter=blob:none", "--", origin, draft.path(percentEncoded: false)]
        try await runShowingProgress(arguments, in: parent, environment: environment, stream: stream)
    }

    /// Only a network's transports: an origin a client sends must not read the host's disk or run a program.
    static let networkOnly =
        ["-c", "protocol.allow=never"]
        + ["https", "http", "ssh", "git"].flatMap { ["-c", "protocol.\($0).allow=always"] }

    /// Runs git, telling each progress line it writes on stderr as ``PlaceLine/progress(_:_:)``.
    ///
    /// - Throws: `PlaceRefusal` by git's words when it fails; `CancellationError` when the client stopped.
    private func runShowingProgress(
        _ arguments: [String],
        in folder: URL,
        environment: [String: String],
        stream: LiveStream
    ) async throws {
        let request = ProcessRequest(
            executable: "git",
            arguments: arguments,
            currentDirectory: folder,
            environment: environment
        )
        var errors = Data()
        var pending: [UInt8] = []
        var status: Int32 = -1
        for try await event in platform.processes.stream(request) {
            switch event {
            case .stdout:
                break
            case .stderr(let data):
                errors.append(data)
                if errors.count > Self.errorsKept { errors = errors.suffix(Self.errorsKept) }
                pending += data
                for line in PlaceGitOutput.takeLines(from: &pending) {
                    if let share = PlaceGitOutput.cloneShare(of: line) {
                        try? await Self.write(.progress(share, line), to: stream)
                    }
                }
            case .exited(let code):
                status = code
            }
        }
        try Task.checkCancellation()
        guard status == 0 else { throw Self.refusal(errors.lossyUTF8) }
    }

    static let errorsKept = 64 * 1024

    /// Why git failed, by its words.
    static func refusal(_ errors: String) -> PlaceRefusal {
        let lowered = errors.lowercased()
        let message = errors.split(whereSeparator: \.isNewline).suffix(3).joined(separator: "\n")
        if lowered.contains("no space left") || lowered.contains("disk quota") { return .noSpace(message) }
        if lowered.contains("already exists and is not an empty directory") { return .folderTaken }
        let access = GitRemoteAccess.reading(status: 1, errors: errors)
        switch access {
        case .denied, .unreachable: return .originUnreachable(message)
        case .reachable, .failed: return .failed(message)
        }
    }

    // MARK: - Bundles

    /// Packs the repository at `path` into a bundle of all its refs, kept under `id` until it is dropped.
    func sendBundle(_ id: UUID, from text: String) async throws -> PlaceBundle {
        let path = try resolve(text)
        let bundle = bundleFile(id)
        if let packed = try? Self.describe(bundle, sha256: platform.sha256) { return packed }
        try FileManager.default.createDirectory(at: bundles, withIntermediateDirectories: true)
        let partial = bundle.appendingPathExtension("partial")
        try? FileManager.default.removeItem(at: partial)
        do {
            try await git.git(["bundle", "create", partial.path(percentEncoded: false), "--all"], in: path)
            try FileManager.default.moveItem(at: partial, to: bundle)
            return try Self.describe(bundle, sha256: platform.sha256)
        } catch {
            // A pack cut short, or failed, leaves nothing the size of the repository behind.
            try? FileManager.default.removeItem(at: partial)
            try? FileManager.default.removeItem(at: bundle)
            if let error = error as? GitError { throw PlaceRefusal.failed(String(describing: error)) }
            throw error
        }
    }

    /// The bytes of the bundle of `id` from `offset`, written to `stream` as they are read.
    func bundleBytes(_ id: UUID, from offset: UInt64, to stream: LiveStream) async {
        let descriptor = open(bundleFile(id).path(percentEncoded: false), O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else {
            stream.finish()
            return
        }
        let reader = Descriptor(descriptor)
        guard let start = off_t(exactly: offset), lseek(descriptor, start, SEEK_SET) >= 0 else {
            stream.finish()
            return
        }
        while !Task.isCancelled {
            guard let piece = try? reader.piece(upTo: 1 << 20), !piece.isEmpty else { break }
            do {
                try await stream.write(Array(piece))
            } catch {
                return
            }
        }
        stream.finish()
    }

    /// Forgets the bundle of `id`.
    func dropBundle(_ id: UUID) {
        try? FileManager.default.removeItem(at: bundleFile(id))
    }

    /// Takes a bundle's bytes and clones `path` from it as the place of `project`, its origin set to `origin`; the
    /// last line on `stream` is the place or why it is not there, and nothing of a failed receipt stays.
    func receiveBundle(_ receipt: PlaceReceipt, bytes: InboundStream, stream: LiveStream) async {
        await make(receipt.path, for: receipt.project, telling: stream) { draft in
            try await self.receive(receipt, into: draft, bytes: bytes, stream: stream)
        }
    }

    private func receive(_ receipt: PlaceReceipt, into draft: URL, bytes: InboundStream, stream: LiveStream)
        async throws
    {
        let (id, origin, bundle) = (receipt.id, receipt.origin, receipt.bundle)
        if let origin { guard GitRemoteAddress.isRemote(origin) else { throw PlaceRefusal.invalidOrigin } }
        try FileManager.default.createDirectory(at: bundles, withIntermediateDirectories: true)
        let file = bundles.appending(path: "\(id.uuidString.lowercased()).received", directoryHint: .notDirectory)
        defer { try? FileManager.default.removeItem(at: file) }
        try await take(bytes, into: file, size: bundle.size, telling: stream)
        guard (try? Self.describe(file, sha256: platform.sha256)) == bundle else { throw PlaceRefusal.damaged }
        let parent = draft.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let arguments = [
            "clone", "--progress", "--", file.path(percentEncoded: false), draft.path(percentEncoded: false),
        ]
        do {
            try await runShowingProgress(arguments, in: parent, environment: ["LC_ALL": "C"], stream: stream)
            if let origin {
                try await git.git(["remote", "set-url", "origin", origin], in: draft)
            } else {
                try await git.git(["remote", "remove", "origin"], in: draft)
            }
        } catch {
            if let error = error as? GitError { throw PlaceRefusal.failed(String(describing: error)) }
            throw error
        }
    }

    /// Writes the upload into `file`, telling on `stream` how many bytes came.
    private func take(_ bytes: InboundStream, into file: URL, size: UInt64, telling stream: LiveStream) async throws {
        let descriptor = open(file.path(percentEncoded: false), O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw Descriptor.lastError }
        let writer = Descriptor(descriptor)
        var count: UInt64 = 0
        var told: UInt64 = 0
        do {
            for try await chunk in bytes {
                guard count + UInt64(chunk.bytes.count) <= size else { throw PlaceRefusal.damaged }
                try writer.writeAll(Data(chunk.bytes))
                count += UInt64(chunk.bytes.count)
                await bytes.processed(chunk)
                if count - told >= WorkspaceMover.receivedStep {
                    told = count
                    try? await Self.write(.received(count), to: stream)
                }
                if chunk.flags.contains(.end) { break }
            }
        } catch is InboundStream.Interruption {
            throw HostError.offline
        }
        try Task.checkCancellation()
        guard count == size else { throw HostError.offline }
    }

    private func bundleFile(_ id: UUID) -> URL {
        bundles.appending(path: "\(id.uuidString.lowercased()).bundle", directoryHint: .notDirectory)
    }

    private static func describe(_ file: URL, sha256: SHA256Source) throws -> PlaceBundle {
        let package = try MovePackage.of(file, sha256: sha256)
        return PlaceBundle(size: package.size, sha256: package.sha256)
    }

    // MARK: - Remove

    /// Takes the place at `path` away: it is held aside, under a hidden name next to where it was, and forgotten.
    ///
    /// - Throws: `PlaceRefusal.notAPlace` for a folder the host keeps as no place, `.hasWorktrees` while workspaces are
    ///   made from it.
    func remove(_ text: String) async throws -> PlaceRemoval {
        let path = try resolve(text)
        guard loaded().places.contains(where: { Self.key($0.path) == Self.key(path) }) else {
            throw PlaceRefusal.notAPlace
        }
        if FileManager.default.fileExists(atPath: path.path(percentEncoded: false)) {
            let worktrees = await repository(at: path).worktrees
            guard worktrees == 0 else { throw PlaceRefusal.hasWorktrees(worktrees) }
        }
        // Re-read after await: another call may have removed the place or changed the list meanwhile.
        var book = loaded()
        guard let place = book.places.first(where: { Self.key($0.path) == Self.key(path) }) else {
            throw PlaceRefusal.notAPlace
        }
        let id = UUID()
        let held = path.deletingLastPathComponent()
            .appending(path: ".drakkar-removed-\(id.uuidString.lowercased())", directoryHint: .isDirectory)
        if FileManager.default.fileExists(atPath: path.path(percentEncoded: false)) {
            do {
                try FileManager.default.moveItem(at: path, to: held)
            } catch {
                throw PlaceRefusal.failed(FileFailure.text(of: error))
            }
        }
        book.places.removeAll { Self.key($0.path) == Self.key(path) }
        book.removed.append(PlaceBookFile.Held(id: id, place: place, folder: held))
        try save(book)
        return PlaceRemoval(id: id, place: place)
    }

    /// Puts a place taken away back where it was.
    ///
    /// - Throws: `PlaceRefusal.unknown` for no removal of `id`; `.folderTaken` when something is at the path again.
    func restore(_ id: UUID) throws -> HostPlace {
        var book = loaded()
        guard let held = book.removed.first(where: { $0.id == id }) else { throw PlaceRefusal.unknown }
        let path = held.place.path
        // The project got another place meanwhile: this one stays aside, for a purge.
        if let other = book.places.first(where: { $0.project == held.place.project }) {
            throw PlaceRefusal.projectHasPlace(other.path)
        }
        if FileManager.default.fileExists(atPath: held.folder.path(percentEncoded: false)) {
            guard !FileManager.default.fileExists(atPath: path.path(percentEncoded: false)) else {
                throw PlaceRefusal.folderTaken
            }
            do {
                try FileManager.default.moveItem(at: held.folder, to: path)
            } catch {
                throw PlaceRefusal.failed(FileFailure.text(of: error))
            }
        }
        book.removed.removeAll { $0.id == id }
        book.places.append(held.place)
        try save(book)
        return held.place
    }

    /// Lets a place taken away go for good: to the machine's trash; off the disk where the machine has none to take it.
    func purge(_ id: UUID) throws {
        var book = loaded()
        guard let held = book.removed.first(where: { $0.id == id }) else { return }
        if FileManager.default.fileExists(atPath: held.folder.path(percentEncoded: false)) {
            do {
                try platform.trash(held.folder)
            } catch {
                guard platform.removesWhatTrashRefuses else { throw PlaceRefusal.failed(FileFailure.text(of: error)) }
                try FileManager.default.removeItem(at: held.folder)
            }
        }
        book.removed.removeAll { $0.id == id }
        try save(book)
    }

    // MARK: - Book

    /// What was at the path of a place before its making.
    private enum FolderBefore {
        case nothing
        case emptyFolder
    }

    /// Notes that a place is being made at `path` for `project`.
    ///
    /// - Returns: What is at `path` now.
    /// - Throws: `PlaceRefusal` when something other than an empty folder is at the path, another making is under way
    ///   there, or the project has a place elsewhere on the machine.
    private func claim(_ path: URL, for project: ProjectID) throws -> FolderBefore {
        if let other = loaded().places.first(where: { $0.project == project }) {
            throw PlaceRefusal.projectHasPlace(other.path)
        }
        guard making[Self.key(path)] == nil else { throw PlaceRefusal.folderTaken }
        // Without the `/` at the end: through it, a file does not read as one.
        let text = Self.key(path)
        var info = stat()
        guard lstat(text, &info) == 0 else {
            guard errno == ENOENT else { throw PlaceRefusal.folderTaken }
            return .nothing
        }
        guard info.st_mode & S_IFMT == S_IFDIR,
            (try? FileManager.default.contentsOfDirectory(atPath: text))?.isEmpty == true
        else { throw PlaceRefusal.folderTaken }
        return .emptyFolder
    }

    /// Puts the repository made in `draft` at `path`, as the place of `project`.
    ///
    /// - Throws: `PlaceRefusal.folderTaken` when anything but an empty folder came to the path meanwhile, which stays as
    ///   it is; the refusals of ``keep(_:)``.
    private func settle(_ draft: URL, at path: URL, for project: ProjectID, before: FolderBefore) throws -> HostPlace {
        let place = HostPlace(project: project, path: path)
        // Re-check after await: the project may have got another place on the machine meanwhile.
        guard var book = try adding(place) else { throw PlaceRefusal.projectHasPlace(path) }
        book.drafts.removeAll { $0 == Self.key(draft) }
        // rename(2) puts a folder only over an empty one: it never replaces what came to the path.
        guard rename(Self.key(draft), Self.key(path)) == 0 else {
            let failure = Descriptor.lastError
            switch failure.code {
            case .EEXIST, .ENOTEMPTY, .ENOTDIR, .EISDIR: throw PlaceRefusal.folderTaken
            default: throw PlaceRefusal.failed(FileFailure.text(of: failure))
            }
        }
        do {
            try save(book)
        } catch {
            if rename(Self.key(path), Self.key(draft)) == 0, before == .emptyFolder {
                try? FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
            }
            throw error
        }
        return place
    }

    /// Writes down `draft` before anything is made in it: a host that stops mid-making leaves it for the next run's
    /// ``sweepLeftDrafts()``.
    private func note(_ draft: URL) throws {
        var book = loaded()
        book.drafts.append(Self.key(draft))
        try save(book)
    }

    /// Drops `draft` from the list once it is gone; one that is still there waits for the next run's sweep.
    private func forget(_ draft: URL) {
        var info = stat()
        guard lstat(Self.key(draft), &info) != 0, errno == ENOENT else { return }
        var book = loaded()
        book.drafts.removeAll { $0 == Self.key(draft) }
        // A failed write logs itself; the entry left over finds no folder next time.
        try? save(book)
    }

    /// Removes the hidden folders makings of an earlier run left, as the list names them, and forgets them.
    func sweepLeftDrafts() {
        var book = loaded()
        guard !book.drafts.isEmpty else { return }
        let underWay = Set(making.values.map { Self.key($0.draft) })
        let kept = Self.sweep(book.drafts, sparing: underWay, log: platform.log)
        guard kept != book.drafts else { return }
        book.drafts = kept
        // A failed write logs itself; the next run sweeps again.
        try? save(book)
    }

    /// Removes each of `drafts` but those `underWay`, when it is still a folder named as a making names its own, never
    /// a link or anything else that came to the path.
    ///
    /// - Returns: The drafts still to remember: those under way and those that could not be removed.
    static func sweep(_ drafts: [String], sparing underWay: Set<String>, log: DrakkarLog) -> [String] {
        drafts.filter { path in
            if underWay.contains(path) { return true }
            let name = URL(filePath: path).lastPathComponent
            guard name.hasPrefix(Self.draftPrefix),
                let id = UUID(uuidString: String(name.dropFirst(Self.draftPrefix.count))),
                name == Self.draftPrefix + id.uuidString.lowercased()
            else { return false }
            var info = stat()
            guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return false }
            do {
                try FileManager.default.removeItem(atPath: path)
                return false
            } catch {
                log.error("A making's folder an earlier run left was not removed", detail: FileFailure.text(of: error))
                return true
            }
        }
    }

    /// Adds `place` to the list.
    private func keep(_ place: HostPlace) throws {
        if let book = try adding(place) { try save(book) }
    }

    /// The list with `place` added; `nil` when it has the place already.
    ///
    /// - Throws: `PlaceRefusal` when the folder is another project's place or the project has a place elsewhere.
    private func adding(_ place: HostPlace) throws -> PlaceBookFile? {
        var book = loaded()
        if let other = book.places.first(where: { Self.key($0.path) == Self.key(place.path) }) {
            guard other.project == place.project else { throw PlaceRefusal.placeOfAnother(other.project) }
            return nil
        }
        if let other = book.places.first(where: { $0.project == place.project }) {
            throw PlaceRefusal.projectHasPlace(other.path)
        }
        book.places.append(place)
        return book
    }

    /// The list as the file holds it, read once: no file is an empty list; a file that does not read is set aside
    /// to `places.broken.json` first, and one of a newer Drakkar, or one that could not be set aside, is never written.
    private func loaded() -> PlaceBookFile {
        if let book { return book }
        let book = read() ?? PlaceBookFile()
        self.book = book
        return book
    }

    private func read() -> PlaceBookFile? {
        guard let file else { return nil }
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch {
            guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else { return nil }
            platform.log.error("places.json does not read", detail: String(describing: error))
            keepsFile = true
            return nil
        }
        if let header = try? JSONDecoder().decode(PlaceBookFile.Header.self, from: data),
            header.version > PlaceBookFile.currentVersion
        {
            keepsFile = true
            return nil
        }
        do {
            return try JSONDecoder().decode(PlaceBookFile.self, from: data)
        } catch {
            platform.log.error("places.json does not read", detail: String(describing: error))
            let broken = file.deletingLastPathComponent().appending(path: "places.broken.json")
            try? FileManager.default.removeItem(at: broken)
            if (try? FileManager.default.moveItem(at: file, to: broken)) == nil { keepsFile = true }
            return nil
        }
    }

    private func save(_ book: PlaceBookFile) throws {
        guard let file else {
            self.book = book
            return
        }
        guard !keepsFile else { throw PlaceRefusal.failed("places.json is kept as it is: it does not read here") }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        do {
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try AtomicFile.write(encoder.encode(book), to: file)
            self.book = book
        } catch {
            platform.log.error("places.json not written", detail: String(describing: error))
            throw PlaceRefusal.failed(FileFailure.text(of: error))
        }
    }

    // MARK: - Words

    private static func write(_ line: PlaceLine, to stream: LiveStream) async throws {
        try await stream.write(Array(try RPCCoding.encoder.encode(line)) + [UInt8(ascii: "\n")])
    }

    /// The error for the client.
    static func hostError(_ error: any Error) -> HostError {
        switch error {
        case let refusal as PlaceRefusal: .place(refusal)
        case let error as HostError: error
        case let error as GitError: .git(error)
        case is CancellationError: .cancelled
        default: .place(.failed(FileFailure.text(of: error)))
        }
    }

    /// The folder the user's `text` names: absolute, or under the home with `~/`.
    ///
    /// - Throws: `PlaceRefusal.invalidPath` for any other text.
    private func resolve(_ text: String) throws -> URL {
        if text == "~" { return Self.folder(home) }
        if text.hasPrefix("~/") {
            return Self.folder(home.appending(path: String(text.dropFirst(2)), directoryHint: .isDirectory))
        }
        guard text.hasPrefix("/"), !text.contains("\0") else { throw PlaceRefusal.invalidPath }
        return Self.folder(URL(filePath: text, directoryHint: .isDirectory))
    }

    /// `path` as a folder.
    static func folder(_ path: URL) -> URL {
        URL(filePath: path.path(percentEncoded: false), directoryHint: .isDirectory).standardizedFileURL
    }

    /// The key two spellings of one folder share.
    static func key(_ path: URL) -> String {
        let text = folder(path).path(percentEncoded: false)
        return text.count > 1 && text.hasSuffix("/") ? String(text.dropLast()) : text
    }

    private static func text(_ result: ProcessResult) -> String {
        result.stdoutText.trimming(.whitespacesAndNewlines)
    }

    private static func lines(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.isEmpty }
    }
}

/// A bundle a client sends, and the place it makes.
struct PlaceReceipt: Sendable {
    var id: UUID
    var project: ProjectID
    /// The place's folder, as the user typed it.
    var path: String
    /// The URL its origin gets; `nil` for a project without one.
    var origin: String?
    var bundle: PlaceBundle
}

/// `places.json`: the places a host keeps and those taken away and held aside.
struct PlaceBookFile: Codable, Hashable, Sendable {
    /// The layout of the file this host writes; a newer one is not written over.
    static let currentVersion = 1

    struct Header: Decodable {
        var version: Int
    }

    /// A place taken away, held aside in `folder`.
    struct Held: Codable, Hashable, Sendable {
        var id: UUID
        var place: HostPlace
        var folder: URL
    }

    var version = Self.currentVersion
    var places: [HostPlace] = []
    var removed: [Held] = []
    /// The paths of the hidden folders of makings begun and not settled, which a host that stopped mid-making left.
    var drafts: [String] = []

    enum CodingKeys: String, CodingKey {
        case version, places, removed, drafts
    }
}

extension PlaceBookFile {
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        places = try container.decode([HostPlace].self, forKey: .places)
        removed = try container.decode([Held].self, forKey: .removed)
        // A file of an earlier host has none.
        drafts = try container.decodeIfPresent([String].self, forKey: .drafts) ?? []
    }
}
