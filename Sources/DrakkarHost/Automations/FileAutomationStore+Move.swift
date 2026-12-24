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

// Moving an automation to another machine: `automation.export` and `delete` with the export's key on the machine it
// leaves, `automation.import` on the one it goes to.
extension FileAutomationStore {
    /// The files a run's record may hold, which a package carries.
    static let runFileNames: Set<String> = [
        AutomationRun.fileName, AutomationRunStore.outputName, AutomationRunStore.resultName,
        AutomationRunStore.reportMarkerName,
    ]

    /// Reads the automation in `slug` to move it.
    ///
    /// - Throws: `HostError.automationMove` while it runs, its Inbox asks, or it is too big; `HostError.automation`
    ///   when the folder is not one that can move.
    func export(_ slug: String) throws(HostError) -> AutomationPackage {
        let (row, automation) = try movable(slug)
        try refuseWhileBusy(automation.id)
        let asks = InboxFolder(places: places).all().contains { item in
            guard item.automationID == automation.id, item.archivedAt == nil else { return false }
            if case .question(_, nil) = item.kind { return true }
            return false
        }
        if asks { throw .automationMove(.waitsForAnswer) }
        return try package(of: row, automation: automation)
    }

    /// The bytes the export of the automation in `slug` would carry now, whether or not it runs: the room its move
    /// needs on the machine it goes to.
    ///
    /// - Throws: `HostError.automationMove(.tooLarge)` past the package's limit, `HostError.automation` when the folder
    ///   is not one that can move.
    func exportSize(_ slug: String) throws(HostError) -> Int {
        let (row, automation) = try movable(slug)
        return try package(of: row, automation: automation).byteCount
    }

    /// Ends a move: moves the folder to the trash while it still holds what was exported, and takes its tick and
    /// Allow away first, so nothing of it starts here again and an Undo brings back a copy that waits for Allow.
    ///
    /// - Parameters:
    ///   - slug: The folder.
    ///   - key: The key of the export.
    ///   - log: Where a tick or Allow that could not be put back goes.
    /// - Returns: Where the trash holds the folder.
    /// - Throws: `HostError.automationMove(.changed)` when it changed since, `.running` when a run started.
    func deleteMoved(_ slug: String, exported key: String, log: DrakkarLog) throws(HostError) -> AutomationDeletion {
        let (row, automation) = try movable(slug)
        let id = automation.id
        try refuseWhileBusy(id)
        guard try package(of: row, automation: automation).key == key else { throw .automationMove(.changed) }
        let restore = keep(id, log: log)
        do throws(AutomationStoreError) {
            try places.approvals.update { $0[id] = nil }
            try places.ticks.update { $0.set(false, for: id, at: now()) }
        } catch {
            restore()
            throw .automation(error)
        }
        // A run that started before its Allow went keeps both: the move waits for it.
        do throws(HostError) {
            try refuseWhileBusy(id)
            var deletion = try mapped { () throws(AutomationStoreError) in try delete(slug) }
            // What an agent asks for went with the automation: an Undo here brings back the copy alone.
            deletion.request = nil
            return deletion
        } catch {
            restore()
            throw error
        }
    }

    /// Writes an automation another machine exported, under its folder name, with its tick, its runs and the times
    /// its schedule counts from; Allow only when what came hashes as the version allowed there.
    ///
    /// An automation of a project names `projectPath` instead of the project's folder there, when one is given: the
    /// project is elsewhere on this machine. Allow is checked against what came, before that, and recorded for the
    /// folder as written: the user's move changes that one field, and nothing else that runs goes unchecked.
    ///
    /// Everything else is in place before the folder is: a scheduler that sees it sees it whole.
    ///
    /// - Parameters:
    ///   - package: What the other machine exported.
    ///   - projectPath: Where the automation's project is on this machine, `nil` to keep the folder it names.
    ///   - log: Where what a failure left, and a request the scheduler did not get, go.
    /// - Returns: The folder it went to, the package's key and whether Allow came with it.
    /// - Throws: `HostError.automationMove(.exists)` when the name or the id is taken here, `.invalidPackage` for
    ///   what is not a package of this build's format, and for a `projectPath` of an automation of no project or
    ///   that is no absolute path; `HostError.automation` when the disk fails, after taking back what it wrote.
    func importPackage(_ package: AutomationPackage, projectPath: String? = nil, log: DrakkarLog) throws(HostError)
        -> AutomationImport
    {
        let automation = try AutomationPackageCheck.check(package)
        let settings = try projectPath.map { path throws(HostError) in try Self.settings(of: automation, in: path) }
        let slug = package.slug
        let taken = reader.folderNames().first { $0.lowercased() == slug.lowercased() }
        if let taken { throw .automationMove(.exists(slug: taken)) }
        if let same = reader.rows().first(where: { $0.entry.automation?.id == automation.id }) {
            throw .automationMove(.exists(slug: same.entry.slug))
        }
        let staging = places.root.appending(path: ".importing-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: staging) }
        try mapped { () throws(AutomationStoreError) in try Self.lay(package.files, in: staging, mode: nil) }
        var contents = try readStaged(staging)
        let hash = (try? contents.hashParts()).map { SHA256Digest.hex(of: Data($0.approvalText.utf8)) }
        let allowed = package.allowed != nil && hash == package.allowed
        if let settings {
            let file = staging.appending(path: Automation.fileName, directoryHint: .notDirectory)
            let mode: mode_t =
                package.files.first { $0.path == Automation.fileName }?.executable == true ? 0o755 : 0o644
            try mapped { () throws(AutomationStoreError) in try AutomationDisk.write(settings, to: file, mode: mode) }
            contents = try readStaged(staging)
        }
        let restore = keep(automation.id, log: log)
        var runs: [URL] = []
        do throws(AutomationStoreError) {
            if allowed {
                try recordPermission(for: contents, in: slug)
            } else {
                // A version this machine allowed before the automation left does not come back allowed.
                try places.approvals.update { $0[automation.id] = nil }
            }
            try places.ticks.update { ticks in
                ticks.set(false, for: automation.id, at: now())
                guard package.enabled else { return }
                ticks.set(true, for: automation.id, at: package.enabledAt.map(Self.date) ?? now())
            }
            try takeRequest(of: package, was: hash, now: contents)
            try layRuns(package.runs, of: automation.id, into: &runs)
            try moveIn(staging, as: slug)
        } catch {
            restore()
            for run in runs { try? FileManager.default.removeItem(at: run) }
            throw .automation(error)
        }
        if package.schedule.lastRun != nil || package.schedule.since != nil {
            // The scheduler's own file: it takes the times on its next look.
            let action = AutomationRequest.Action.adoptSchedule(
                automationID: automation.id,
                lastRun: package.schedule.lastRun.map(Self.date),
                since: package.schedule.since.map(Self.date)
            )
            do throws(AutomationStoreError) {
                try AutomationRequestFolder(places: places, log: log).submit(action, now: now())
            } catch {
                // The move stands: the schedule counts from the moment the scheduler first sees it.
                log.error("A moved automation's schedule times were not passed on", error: error)
            }
        }
        return AutomationImport(slug: slug, key: package.key, allowed: allowed)
    }

    private func takeRequest(of package: AutomationPackage, was: String?, now contents: AutomationFolderContents)
        throws(AutomationStoreError)
    {
        guard var request = package.request else { return }
        // The pane is of the machine it left.
        request.change.agentID = nil
        if case .add(let added) = request.change.kind {
            guard added == was, let parts = try? contents.hashParts() else { return }
            request.change.kind = .add(hash: SHA256Digest.hex(of: Data(parts.approvalText.utf8)))
        }
        let taken = request
        try change { $0.put(taken) }
    }

    // MARK: - The parts

    /// What the folder laid out at `staging` holds.
    ///
    /// - Throws: `HostError.automationMove(.invalidPackage)` for a folder that cannot run.
    private func readStaged(_ staging: URL) throws(HostError) -> AutomationFolderContents {
        do throws(AutomationFolderRefusal) {
            return try AutomationFolderContents.read(staging, hashing: reader.hashing)
        } catch {
            throw .automationMove(.invalidPackage(ErrorText.of(error)))
        }
    }

    /// The `automation.json` of `automation` naming the project at `path` on this machine.
    ///
    /// The client's path is checked before it goes in: an absolute path of a folder here.
    ///
    /// - Throws: `HostError.automationMove(.invalidPackage)` for an automation of no project, a path the file cannot
    ///   name, or one of no folder here.
    private static func settings(of automation: Automation, in path: String) throws(HostError) -> Data {
        guard automation.projectPath != nil else {
            throw .automationMove(.invalidPackage("\(automation.name) belongs to no project."))
        }
        var moved = automation
        moved.projectPath = path
        guard let data = try? moved.encoded(), (try? Automation.parse(data))?.projectPath == path else {
            throw .automationMove(.invalidPackage("\(path) isn't an absolute path."))
        }
        var info = stat()
        guard stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
            throw .automationMove(.invalidPackage("\(path) isn't a folder on this machine."))
        }
        return data
    }

    /// Remembers the Allow and the tick of `id` as they are now.
    ///
    /// - Returns: What puts them back; a failure goes to `log`, as the caller has an error of its own to tell.
    private func keep(_ id: UUID, log: DrakkarLog) -> () -> Void {
        let ticks = places.ticks.read()
        let allowed = places.approvals.read()[id]
        let request = requests.read()[id]
        return { [places, now] in
            do throws(AutomationStoreError) {
                try self.change { requests in
                    requests.drop { $0.change.automation == id }
                    if let request { requests.put(request) }
                }
                try places.approvals.update { $0[id] = allowed }
                try places.ticks.update { current in
                    current.set(false, for: id, at: now())
                    guard ticks.contains(id) else { return }
                    current.set(true, for: id, at: ticks.moment(of: id) ?? now())
                }
            } catch {
                log.error("An automation's Allow or tick was not put back", error: error)
            }
        }
    }

    /// The row of `slug` and its automation, when it is one that can move: readable, and the only one with its id.
    private func movable(_ slug: String) throws(HostError) -> (AutomationRow, Automation) {
        let rows = reader.rows()
        guard let row = rows.first(where: { $0.entry.slug == slug }) else {
            throw .automation(.noSuchFolder(slug: slug))
        }
        guard let automation = row.entry.automation, row.contents != nil else {
            throw .automation(.refused(reason: row.entry.brokenReason ?? "\(slug) can't be read."))
        }
        let others = rows.filter { $0.entry.slug != slug && $0.entry.automation?.id == automation.id }
        if let other = others.first {
            throw .automation(.refused(reason: "\(other.entry.slug) has the same id. Change one of the ids first."))
        }
        return (row, automation)
    }

    /// Refuses while a run of `id` goes on or is asked for, or an answer waits to go on with its session.
    private func refuseWhileBusy(_ id: UUID) throws(HostError) {
        let runs = AutomationRunStore(places: places, log: DrakkarLog.silent)
        if runs.running().contains(where: { $0.automationID == id }) { throw .automationMove(.running) }
        let inbox = InboxFolder(places: places)
        let asked = !AutomationRequestFolder(places: places, log: DrakkarLog.silent).pending { request in
            switch request.action {
            case .runNow(let automation): automation == id
            case .answer(let item, _): inbox.item(item)?.automationID == id
            default: false
            }
        }.isEmpty
        if asked { throw .automationMove(.running) }
    }

    /// The package of a folder as it is now.
    private func package(of row: AutomationRow, automation: Automation) throws(HostError) -> AutomationPackage {
        let id = automation.id
        let files = try mapped { () throws(AutomationStoreError) in
            try Self.files(in: places.automation(row.entry.slug))
        }
        let size = files.reduce(0) { $0 + $1.data.count }
        guard size <= AutomationPackage.byteLimit else { throw .automationMove(.tooLarge) }
        let ticks = places.ticks.read()
        let times = scheduleTimes(of: id)
        let runs = runFiles(of: id, budget: AutomationPackage.byteLimit - size)
        guard size + runs.bytes <= AutomationPackage.byteLimit else { throw .automationMove(.tooLarge) }
        return AutomationPackage(
            slug: row.entry.slug,
            files: files,
            enabled: ticks.contains(id),
            enabledAt: ticks.moment(of: id).map(Timestamp.init),
            schedule: .init(lastRun: times.lastRun.map(Timestamp.init), since: times.since.map(Timestamp.init)),
            allowed: row.holdsPermission ? row.entry.hash : nil,
            runs: runs.runs,
            request: requests.read()[id]
        )
    }

    /// The schedule's times of `id`: the scheduler's, or, before it adopted them, those an import asked it to adopt.
    ///
    /// The export right after an import, and its key, then read what the scheduler is about to write: a move back
    /// keeps the times, and the scheduler's adoption between export and delete changes nothing the key reads.
    private func scheduleTimes(of id: UUID) -> AutomationScheduleTimes.Times {
        let times = places.schedule.read()[id]
        guard times.lastRun == nil, times.since == nil else { return times }
        let adoption = AutomationRequestFolder(places: places, log: DrakkarLog.silent).pending { request in
            if case .adoptSchedule(id, _, _) = request.action { true } else { false }
        }.first
        guard case .adoptSchedule(_, let lastRun, let since)? = adoption?.action else { return times }
        return AutomationScheduleTimes.Times(lastRun: lastRun, since: since)
    }

    /// The records of the runs of `id`, newest first; a run's output only while it fits in `budget` with the rest.
    private func runFiles(of id: UUID, budget: Int) -> (runs: [AutomationPackage.Run], bytes: Int) {
        let store = AutomationRunStore(places: places, log: DrakkarLog.silent)
        var records: [AutomationPackage.Run] = []
        var outputs: [Int: AutomationPackage.File] = [:]
        var bytes = 0
        for run in store.runs(of: id) {
            let folder = store.folder(of: run)
            var files: [AutomationPackage.File] = []
            for name in AutomationDisk.names(in: folder).sorted() where Self.runFileNames.contains(name) {
                let path = folder.appending(path: name, directoryHint: .notDirectory).path(percentEncoded: false)
                let limit = AutomationPackage.byteLimit
                guard let data = AutomationDisk.readRegularFile(atPath: path, limit: limit) else { continue }
                let file = AutomationPackage.File(path: name, data: data)
                if name == AutomationRunStore.outputName {
                    outputs[records.count] = file
                } else {
                    files.append(file)
                    bytes += data.count
                }
            }
            records.append(AutomationPackage.Run(id: run.id, files: files))
        }
        // The newest runs keep their output first: what is left out is the oldest.
        for index in records.indices {
            guard let output = outputs[index], bytes + output.data.count <= budget else { continue }
            records[index].files.append(output)
            records[index].files.sort { Array($0.path.utf8).lexicographicallyPrecedes(Array($1.path.utf8)) }
            bytes += output.data.count
        }
        return (records, bytes)
    }

    /// Every file of a folder, `data/` too, in byte order of their paths.
    ///
    /// - Throws: `AutomationStoreError.refused` for a link or a special file: neither moves.
    static func files(in folder: URL) throws(AutomationStoreError) -> [AutomationPackage.File] {
        var files: [AutomationPackage.File] = []
        try collect(in: folder, relative: "", into: &files)
        return files.sorted { Array($0.path.utf8).lexicographicallyPrecedes(Array($1.path.utf8)) }
    }

    private static func collect(
        in folder: URL,
        relative: String,
        into files: inout [AutomationPackage.File]
    ) throws(AutomationStoreError) {
        for name in AutomationDisk.names(in: folder) {
            let path = relative.isEmpty ? name : "\(relative)/\(name)"
            let url = folder.appending(path: name, directoryHint: .notDirectory)
            var info = stat()
            guard lstat(url.path(percentEncoded: false), &info) == 0 else {
                throw .refused(reason: "\(path) can't be read.")
            }
            switch info.st_mode & S_IFMT {
            case S_IFDIR:
                try collect(in: url, relative: path, into: &files)
            case S_IFREG:
                let limit = AutomationPackage.byteLimit
                guard let data = AutomationDisk.readRegularFile(atPath: url.path(percentEncoded: false), limit: limit)
                else { throw .refused(reason: "\(path) can't be read.") }
                files.append(AutomationPackage.File(path: path, executable: info.st_mode & 0o111 != 0, data: data))
            default:
                throw .refused(reason: "\(path) is a link or a special file, which doesn't move with an automation.")
            }
        }
    }

    /// Writes `files` into `folder`, which must not exist yet; each with its execute bit, or all with `mode`.
    private static func lay(_ files: [AutomationPackage.File], in folder: URL, mode: mode_t?)
        throws(AutomationStoreError)
    {
        do {
            // The machine's first automation comes before its `automations/` does.
            try FileManager.default.createDirectory(
                at: folder.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        } catch {
            throw .writeFailed(path: folder.path(percentEncoded: false), reason: ErrorText.of(error))
        }
        for file in files {
            let target = folder.appending(path: file.path, directoryHint: .notDirectory)
            try AutomationDisk.write(file.data, to: target, mode: mode ?? (file.executable ? 0o755 : 0o644))
        }
    }

    /// Writes the records of runs this machine does not have yet, each whole before it is listed.
    ///
    /// - Parameters:
    ///   - runs: The records.
    ///   - id: Their automation.
    ///   - written: Takes each record written, for a failure after it to take back.
    /// - Throws: `AutomationStoreError.writeFailed`.
    private func layRuns(
        _ runs: [AutomationPackage.Run],
        of id: UUID,
        into written: inout [URL]
    ) throws(AutomationStoreError) {
        let root = places.runs.appending(path: id.uuidString.lowercased(), directoryHint: .isDirectory)
        for run in runs {
            let target = root.appending(path: run.id.uuidString.lowercased(), directoryHint: .isDirectory)
            guard AutomationDisk.mode(of: target) == nil else { continue }
            do {
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            } catch {
                throw .writeFailed(path: root.path(percentEncoded: false), reason: ErrorText.of(error))
            }
            let staging = root.appending(path: ".importing-\(UUID().uuidString)", directoryHint: .isDirectory)
            do throws(AutomationStoreError) {
                try Self.lay(run.files, in: staging, mode: 0o600)
                try Self.rename(staging, to: target)
                written.append(target)
            } catch {
                try? FileManager.default.removeItem(at: staging)
                throw error
            }
        }
    }

    /// Puts the laid out folder in place as `slug`.
    private func moveIn(_ staging: URL, as slug: String) throws(AutomationStoreError) {
        try Self.rename(staging, to: places.automation(slug))
    }

    private static func rename(_ source: URL, to target: URL) throws(AutomationStoreError) {
        do {
            try FileManager.default.moveItem(at: source, to: target)
        } catch {
            throw .writeFailed(path: target.path(percentEncoded: false), reason: ErrorText.of(error))
        }
    }

    private static func date(_ time: Timestamp) -> Date {
        Date(timeIntervalSince1970: Double(time.rawValue) / 1000)
    }

    /// Runs a step of the store, its refusal as the host's error.
    private func mapped<Value>(_ step: () throws(AutomationStoreError) -> Value) throws(HostError) -> Value {
        do throws(AutomationStoreError) {
            return try step()
        } catch {
            throw .automation(error)
        }
    }
}

/// What a package must be before anything of it is written.
enum AutomationPackageCheck {
    /// Checks a package of another machine's.
    ///
    /// - Returns: The automation its `automation.json` holds.
    /// - Throws: `HostError.automationMove(.invalidPackage)` naming what is wrong, `.tooLarge`.
    static func check(_ package: AutomationPackage) throws(HostError) -> Automation {
        guard package.version == AutomationPackage.currentVersion else {
            throw invalid("It's format \(package.version); this Drakkar reads \(AutomationPackage.currentVersion).")
        }
        guard AutomationService.isFolderName(package.slug) else {
            throw invalid("\(package.slug) isn't a folder name.")
        }
        guard package.byteCount <= AutomationPackage.byteLimit else { throw .automationMove(.tooLarge) }
        try checkPaths(package.files.map(\.path))
        guard let settings = package.files.first(where: { $0.path == Automation.fileName }) else {
            throw invalid("\(Automation.fileName) is missing.")
        }
        let automation: Automation
        do throws(AutomationFileError) {
            automation = try Automation.parse(settings.data)
        } catch {
            throw invalid(ErrorText.of(error))
        }
        if let request = package.request { try check(request, of: automation) }
        for run in package.runs {
            for file in run.files where !FileAutomationStore.runFileNames.contains(file.path) {
                throw invalid("\(file.path) isn't a file of a run's record.")
            }
            guard Set(run.files.map(\.path)).count == run.files.count,
                let record = run.files.first(where: { $0.path == AutomationRun.fileName }),
                let parsed = try? AutomationRun.parse(record.data),
                parsed.id == run.id, parsed.automationID == automation.id
            else { throw invalid("The record of run \(run.id.uuidString.lowercased()) isn't this automation's.") }
        }
        return automation
    }

    private static func check(_ request: AutomationChangeRequest, of automation: Automation) throws(HostError) {
        guard request.change.automation == automation.id else {
            throw invalid("The change an agent asks for isn't this automation's.")
        }
        guard case .save(let edit) = request.change.kind else { return }
        for path in edit.files.map(\.path) {
            guard let path, !Automation.isSettingsFile(path) else {
                throw invalid("The change an agent asks for writes \(Automation.fileName) itself.")
            }
            try checkPaths([path])
        }
    }

    /// Lets through only paths inside the folder: no `.` or `..`, no empty part, none twice, and no file where
    /// another path needs a folder.
    private static func checkPaths(_ paths: [String]) throws(HostError) {
        var seen: Set<String> = []
        for path in paths {
            let parts = path.split(separator: "/", omittingEmptySubsequences: false)
            guard !path.isEmpty, !path.contains("\0"),
                !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." })
            else { throw invalid("\(path) isn't a path inside the automation's folder.") }
            guard seen.insert(path).inserted else { throw invalid("\(path) comes twice.") }
        }
        for path in paths {
            var folder = ""
            for part in path.split(separator: "/").dropLast() {
                folder = folder.isEmpty ? String(part) : "\(folder)/\(part)"
                if seen.contains(folder) { throw invalid("\(folder) is a file and a folder.") }
            }
        }
    }

    private static func invalid(_ reason: String) -> HostError {
        .automationMove(.invalidPackage(reason))
    }
}
