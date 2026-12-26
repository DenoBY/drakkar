import DrakkarModel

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

/// A folder under `automations/` with everything found out about it.
struct AutomationRow: Sendable {
    var entry: AutomationEntry
    /// What was read, `nil` when the folder cannot be read or is a link.
    var contents: AutomationFolderContents?
    /// The version on disk is the one allowed, and the row is not a second folder with its `id`.
    var holdsPermission: Bool
}

/// Reads automations' folders and the host's files about them; writes nothing but an empty `data/`.
///
/// Every side reads through it, fresh on every call.
struct AutomationFolderReader: Sendable {
    /// The name of the prompt file in the folder.
    static let promptFile = Automation.promptFileName
    private static let watchLatency = Duration.milliseconds(500)

    let places: AutomationPlaces
    let loading: any FlowLoadCommands
    let hashing: SHA256Source

    /// One folder as a pass over the disk saw it, before other folders are looked at.
    private struct Scan {
        var slug: String
        var contents: AutomationFolderContents?
        var parts: AutomationHashParts?
        var hash: String?
        var automation: Automation?
        /// Why it cannot run, whatever else is true of it.
        var problem: String?
    }

    /// Reads every folder, in byte order of their names.
    func rows() -> [AutomationRow] {
        let approvals = places.approvals.read()
        let ticks = places.ticks.read()
        let times = places.schedule.read()
        let requests = places.changeRequests.read()
        var scans = folderNames().map(scan)
        let duplicates = markDuplicates(&scans, approvals: approvals)
        return scans.map { scan in
            let id = scan.automation?.id
            let allowed = id.flatMap { approvals[$0] }
            let holdsPermission = scan.problem == nil && allowed?.hash == scan.hash
            return AutomationRow(
                entry: AutomationEntry(
                    slug: scan.slug,
                    folder: places.automation(scan.slug),
                    automation: scan.automation,
                    status: status(of: scan, allowed: allowed, holdsPermission: holdsPermission),
                    hash: scan.hash,
                    isEnabled: id.map(ticks.contains) == true && !duplicates.contains(scan.slug),
                    lastRun: id.flatMap { times[$0].lastRun },
                    enabledAt: id.flatMap(ticks.moment(of:)),
                    asked: duplicates.contains(scan.slug)
                        ? nil : id.flatMap { requests[$0] }.flatMap { asked($0, of: scan) }
                ),
                contents: scan.contents,
                holdsPermission: holdsPermission
            )
        }
    }

    /// Reads the folder `slug` among all the others: whether its `id` is a duplicate depends on them.
    func row(_ slug: String) -> AutomationRow? {
        rows().first { $0.entry.slug == slug }
    }

    /// The names of the folders under `automations/`; hidden names are Drakkar's temporary ones.
    func folderNames() -> [String] {
        AutomationDisk.names(in: places.root)
            .filter { name in
                let mode = AutomationDisk.mode(of: places.automation(name))
                return !name.hasPrefix(".") && (mode == S_IFDIR || mode == S_IFLNK)
            }
            .sorted { Array($0.utf8).lexicographicallyPrecedes(Array($1.utf8)) }
    }

    private func scan(_ slug: String) -> Scan {
        var scan = Scan(slug: slug)
        guard AutomationDisk.mode(of: places.automation(slug)) == S_IFDIR else {
            scan.problem = "\(slug) is a symbolic link. An automation's folder can't be a link."
            return scan
        }
        let contents: AutomationFolderContents
        do throws(AutomationFolderRefusal) {
            contents = try AutomationFolderContents.read(places.automation(slug), hashing: hashing)
        } catch {
            scan.problem = ErrorText.of(error)
            return scan
        }
        scan.contents = contents
        do throws(AutomationFileError) {
            if let settings = contents.settings { scan.automation = try Automation.parse(settings) }
        } catch {
            scan.problem = ErrorText.of(error)
        }
        do throws(AutomationFolderRefusal) {
            let parts = try contents.hashParts()
            scan.parts = parts
            scan.hash = SHA256Digest.hex(of: Data(parts.approvalText.utf8))
        } catch {
            scan.problem = ErrorText.of(error)
        }
        scan.problem = scan.problem ?? contentProblem(contents, automation: scan.automation)
        return scan
    }

    private func contentProblem(_ contents: AutomationFolderContents, automation: Automation?) -> String? {
        guard let automation else {
            return contents.holds(Automation.fileName)
                ? "\(Automation.fileName) is too big to read."
                : "\(Automation.fileName) is missing."
        }
        if !contents.holds(Self.promptFile) { return "\(Self.promptFile) is missing." }
        if let script = automation.runFirst, !contents.holds(script) { return "Run first: \(script) is missing." }
        if let script = automation.runAfter, !contents.holds(script) { return "Run after: \(script) is missing." }
        return nil
    }

    /// Gives every folder but one its reason when they share an `id`.
    ///
    /// The folder that was allowed stays the first, whatever the names: a copy whose name sorts earlier, even an exact
    /// one, must not take the place of what runs and its `data/`. Then any folder with the allowed version, as one
    /// renamed from outside has; with none, the first by name.
    ///
    /// - Returns: The slugs of the second folders.
    private func markDuplicates(_ scans: inout [Scan], approvals: AutomationApprovals) -> Set<String> {
        var firsts: [UUID: (slug: String, rank: Int)] = [:]
        for scan in scans where scan.problem == nil {
            guard let id = scan.automation?.id else { continue }
            let allowed = approvals[id]
            let rank = allowed?.hash != scan.hash ? 0 : allowed?.slug != scan.slug ? 1 : 2
            if (firsts[id]?.rank ?? -1) < rank {
                firsts[id] = (scan.slug, rank)
            }
        }
        var duplicates: Set<String> = []
        for index in scans.indices where scans[index].problem == nil {
            guard let id = scans[index].automation?.id, let first = firsts[id], first.slug != scans[index].slug else {
                continue
            }
            scans[index].problem =
                "Same id as the automation in \(first.slug). This one doesn't run until its id changes."
            duplicates.insert(scans[index].slug)
        }
        return duplicates
    }

    private func status(
        of scan: Scan,
        allowed: AutomationApprovals.Allowed?,
        holdsPermission: Bool
    ) -> AutomationStatus {
        if let problem = scan.problem { return .broken(reason: problem) }
        guard let automation = scan.automation, let parts = scan.parts, let contents = scan.contents,
            let hash = scan.hash
        else {
            return .broken(reason: "\(scan.slug) can't be checked.")
        }
        guard holdsPermission else {
            let runs = runItems(of: automation, parts: parts, contents: contents)
            return .waitsForAllow(request(hash: hash, parts: parts, runs: runs, allowed: allowed))
        }
        // After the Allow check: what waits still shows what it asks for, also when the project it names is gone.
        if let project = automation.projectPath, !AutomationDisk.isFolder(project) {
            return .broken(reason: "Project not found: \(project)")
        }
        return .runnable
    }

    private static let shownTextLimit = 1 << 20

    /// What `request` asks of the folder as it is now; `nil` when it changes nothing, and for a new automation whose
    /// folder changed since the agent saved it, which is a change like any other.
    private func asked(_ request: AutomationChangeRequest, of scan: Scan) -> AutomationAsked? {
        guard let current = scan.automation, let contents = scan.contents, let parts = scan.parts, let hash = scan.hash
        else { return nil }
        let runs = runItems(of: current, parts: parts, contents: contents)
        func asked(
            _ automation: Automation,
            _ allow: AutomationAllowRequest,
            texts: [AutomationTextChange] = [],
            problem: String?
        ) -> AutomationAsked {
            AutomationAsked(
                id: request.id,
                author: request.author,
                agentID: request.change.agentID,
                automation: automation,
                request: allow,
                texts: texts,
                problem: problem
            )
        }
        switch request.change.kind {
        case .add(let added):
            guard added == hash else { return nil }
            let allow = self.request(hash: hash, parts: parts, runs: runs, allowed: nil)
            return asked(current, allow, problem: scan.problem)
        case .save(let edit):
            let automation = edit.settings(over: current) ?? current
            var then = contents.laying(edit)
            if automation != current, let settings = try? automation.encoded() {
                then.put(
                    settings,
                    path: Automation.fileName,
                    executable: contents.isExecutable(Automation.fileName) ?? false
                )
            }
            guard let laid = try? then.hashParts(), laid != parts else { return nil }
            let works = AutomationApprovals.Allowed(
                hash: hash,
                slug: scan.slug,
                files: parts.files.map { .init(path: $0.path, executable: $0.executable, digest: $0.digest) },
                runs: runs
            )
            let allow = self.request(
                hash: SHA256Digest.hex(of: Data(laid.approvalText.utf8)),
                parts: laid,
                runs: runItems(of: automation, parts: laid, contents: then),
                allowed: works
            )
            return asked(
                automation,
                allow,
                texts: texts(of: edit, in: scan.slug),
                problem: contentProblem(then, automation: automation)
            )
        }
    }

    private func texts(of edit: AutomationEdit, in slug: String) -> [AutomationTextChange] {
        edit.files.compactMap { file in
            guard case .write(let path, let data, _) = file, data.count <= Self.shownTextLimit,
                let new = String(bytes: data, encoding: .utf8)
            else { return nil }
            let url = places.automation(slug).appending(path: path, directoryHint: .notDirectory)
            let old: String
            if AutomationDisk.mode(of: url) == nil {
                old = ""
            } else {
                let read = AutomationDisk.readRegularFile(
                    atPath: url.path(percentEncoded: false),
                    limit: Self.shownTextLimit
                )
                guard let text = read.flatMap({ String(bytes: $0, encoding: .utf8) }) else { return nil }
                old = text
            }
            let change = AutomationTextChange(path: path, from: old, to: new)
            return change.added.isEmpty && change.removed.isEmpty ? nil : change
        }
    }

    private func request(
        hash: String,
        parts: AutomationHashParts,
        runs: [AutomationRunItem],
        allowed: AutomationApprovals.Allowed?
    ) -> AutomationAllowRequest {
        AutomationAllowRequest(
            hash: hash,
            isNewAutomation: allowed == nil,
            changes: changes(from: allowed?.files ?? [], to: parts.files),
            runs: runs.map { AutomationAllowRequest.Run(item: $0, isNew: allowed?.runs.contains($0) != true) },
            removedRuns: (allowed?.runs ?? []).filter { !runs.contains($0) }
        )
    }

    private func changes(
        from old: [AutomationApprovals.Allowed.File],
        to new: [AutomationHashParts.File]
    ) -> [AutomationFileChange] {
        let oldFiles = Dictionary(old.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        var changes: [AutomationFileChange] = []
        for file in new {
            guard let before = oldFiles[file.path] else {
                changes.append(AutomationFileChange(path: file.path, kind: .added))
                continue
            }
            if before.digest != file.digest || before.executable != file.executable {
                changes.append(AutomationFileChange(path: file.path, kind: .changed))
            }
        }
        let current = Set(new.map(\.path))
        changes += old.filter { !current.contains($0.path) }.map { AutomationFileChange(path: $0.path, kind: .removed) }
        return changes.sorted { Array($0.path.utf8).lexicographicallyPrecedes(Array($1.path.utf8)) }
    }

    /// Lists everything that will run in this version: settings, then the folder's scripts, then what skills run.
    func runItems(
        of automation: Automation,
        parts: AutomationHashParts,
        contents: AutomationFolderContents
    ) -> [AutomationRunItem] {
        var items: [AutomationRunItem] = []
        if automation.agent != .impliedAgent {
            items.append(.init(kind: .agent, value: automation.agent.rawValue))
        }
        if let project = automation.projectPath { items.append(.init(kind: .project, value: project)) }
        items += automation.tools.map { .init(kind: .tool, value: $0) }
        if let script = automation.runFirst { items.append(.init(kind: .runFirst, value: script)) }
        if let script = automation.runAfter { items.append(.init(kind: .runAfter, value: script)) }
        let named = [automation.runFirst, automation.runAfter]
        for file in parts.files where Self.isScript(file) && !named.contains(file.path) {
            items.append(.init(kind: .script, value: file.path))
        }
        for path in contents.skillTexts.keys.sorted() {
            items += loading.loadCommands(in: contents.skillTexts[path] ?? "").map { .init(kind: .command, value: $0) }
        }
        items += contents.unreadSkillFiles.sorted().map { .init(kind: .command, value: "\($0) (can't be listed)") }
        return items
    }

    private static func isScript(_ file: AutomationHashParts.File) -> Bool {
        let lowered = file.path.lowercased()
        return file.executable || lowered.hasSuffix(".sh") || lowered.hasSuffix(".py")
    }

    /// Checks one automation right before a step of its run.
    func check(_ id: UUID, inFolder slug: String) -> AutomationCheck {
        guard let entry = row(slug)?.entry else {
            return .refused(reason: "The folder \(slug) was renamed or removed.")
        }
        if case .broken(let reason) = entry.status { return .refused(reason: reason) }
        guard let automation = entry.automation, automation.id == id, let hash = entry.hash else {
            return .refused(reason: "The folder \(slug) now holds another automation.")
        }
        if case .waitsForAllow(let request) = entry.status { return .waitsForAllow(request) }
        return .ready(automation: automation, folder: entry.folder, hash: hash)
    }

    /// Returns the automation's `data/`, creating it when needed.
    func dataFolder(of slug: String) throws(AutomationStoreError) -> URL {
        guard AutomationDisk.mode(of: places.automation(slug)) == S_IFDIR else { throw .noSuchFolder(slug: slug) }
        let data = places.automation(slug).appending(path: AutomationHashParts.dataFolder, directoryHint: .isDirectory)
        switch AutomationDisk.mode(of: data) {
        case nil:
            do {
                try FileManager.default.createDirectory(at: data, withIntermediateDirectories: false)
            } catch {
                throw .writeFailed(path: data.path(percentEncoded: false), reason: ErrorText.of(error))
            }
        case S_IFDIR:
            break
        default:
            throw .refused(reason: "\(slug)/\(AutomationHashParts.dataFolder) isn't a plain folder.")
        }
        return data
    }

    /// Streams a value whenever something under `automations/` changes that could change a status.
    func changes(watcher: (any FolderWatcher)?) -> AsyncStream<Void> {
        let root = places.root
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // The watcher reports real paths, and the data folder may sit behind a link.
        let rootPath = PathKey.realIfPresent(root) ?? root.path(percentEncoded: false)
        guard let watcher else { return AsyncStream { $0.finish() } }
        let events = watcher.changes(under: root, latency: Self.watchLatency)
        return AsyncStream { continuation in
            let watch = Task {
                for await batch in events where batch.contains(where: { Self.matters($0, underRoot: rootPath) }) {
                    continuation.yield()
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in watch.cancel() }
        }
    }

    /// Whether an event can change a status: not what goes on inside `data/`, nor Finder's or Drakkar's own files.
    static func matters(_ event: FileEvent, underRoot root: String) -> Bool {
        if event.flags.contains(.mustRescan) { return true }
        guard let inner = PathKey.relative(event.path, to: root) else { return false }
        let parts = inner.split(separator: "/")
        guard let first = parts.first, !first.hasPrefix(".") else { return false }
        if parts.count > 2, parts[1] == AutomationHashParts.dataFolder { return false }
        return parts.last != ".DS_Store"
    }
}
