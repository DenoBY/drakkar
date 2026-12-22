import DrakkarLocalFiles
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

/// The records of runs: `automation-runs/<automation>/<run>/`, read by anyone and written by the scheduler.
///
/// The Inbox tools of a run add its marker and result to the run's folder; `run.json` has one writer.
package struct AutomationRunStore: Sendable {
    /// How many records an automation keeps.
    static let keptRuns = 100
    /// The name of the full output in a run's folder.
    static let outputName = "output.log"
    /// The name of the result in a run's folder, which `Run after` gets.
    static let resultName = "result.md"
    static let reportMarkerName = "reported"

    enum RunVersions: Int, DataFileVersions {
        case v1 = 1
        case v2 = 2

        static let kind = DataFileKind.userData

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1: Self.namingAgent(file)
            case .v2: nil
            }
        }

        private static func namingAgent(_ file: JSONValue) -> JSONValue? {
            guard case .object(var run) = file else { return nil }
            let onlyAgentOfVersion1 = "claude"
            run["agent"] = .string(onlyAgentOfVersion1)
            return .object(run)
        }
    }

    /// `automation-runs/`, for watching.
    let root: URL
    let log: DrakkarLog

    /// The runs of the data folder `folder`, for a part of the machine that is not its host, such as a harness.
    package init(folder: URL, log: DrakkarLog = .silent) {
        self.init(places: AutomationPlaces(folder: folder), log: log)
    }

    init(places: AutomationPlaces, log: DrakkarLog) {
        root = places.runs
        self.log = log
    }

    private func folder(of automation: UUID) -> URL {
        root.appending(path: automation.uuidString.lowercased(), directoryHint: .isDirectory)
    }

    /// Returns the folder of one run's record.
    func folder(of run: AutomationRun) -> URL {
        folder(of: run.automationID).appending(path: run.id.uuidString.lowercased(), directoryHint: .isDirectory)
    }

    /// Returns the file of a run's full output, which grows while it runs.
    package func outputFile(of run: AutomationRun) -> URL {
        folder(of: run).appending(path: Self.outputName, directoryHint: .notDirectory)
    }

    /// Returns the file of a run's result.
    package func resultFile(of run: AutomationRun) -> URL {
        folder(of: run).appending(path: Self.resultName, directoryHint: .notDirectory)
    }

    /// Returns what a run printed so far, nothing when it printed nothing.
    func output(of run: AutomationRun) -> Data {
        ((try? StoredFile.read(outputFile(of: run))) ?? nil) ?? Data()
    }

    /// Returns a run's result, `nil` when it has none.
    func result(of run: AutomationRun) -> String? {
        ((try? StoredFile.read(resultFile(of: run))) ?? nil).flatMap { String(bytes: $0, encoding: .utf8) }
    }

    /// Writes a record in one step.
    ///
    /// - Throws: `AutomationStoreError.writeFailed`.
    package func write(_ run: AutomationRun) throws(AutomationStoreError) {
        let file = folder(of: run).appending(path: AutomationRun.fileName, directoryHint: .notDirectory)
        try AutomationDisk.write(run, to: AutomationRecordFile.at(file, versions: RunVersions.self))
    }

    /// Creates a run's empty output file, which a reader can follow before the run prints anything.
    ///
    /// - Throws: `AutomationStoreError.writeFailed`.
    func createOutput(of run: AutomationRun) throws(AutomationStoreError) {
        try AutomationDisk.write(Data(), to: outputFile(of: run), mode: 0o600)
    }

    /// Appends a piece of a run's output; past ``liveOutputBytes`` the file takes no more until the run ends.
    func appendOutput(_ data: Data, of run: AutomationRun) {
        let path = outputFile(of: run).path(percentEncoded: false)
        let descriptor = open(path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return }
        let file = Descriptor(descriptor)
        var info = stat()
        guard fstat(descriptor, &info) == 0, Int(info.st_size) < Self.liveOutputBytes else { return }
        do {
            try file.writeAll(data)
        } catch {
            log.error("A run's output was not written", error: error)
        }
    }

    /// How much of a run's output its file keeps once the run ended: the last megabyte.
    static let keptOutputBytes = 1024 * 1024
    /// How far a run's output file grows while the run goes, for those who follow it; then the file waits for the
    /// end of the run, which leaves it the last ``keptOutputBytes``.
    static let liveOutputBytes = 8 * 1024 * 1024

    /// Leaves a run that printed more than ``keptOutputBytes`` its last part, from a whole line, after a line that
    /// says how much went.
    ///
    /// The file is replaced, not cut in place: one who follows it sees its stream end rather than the start again.
    ///
    /// - Parameters:
    ///   - run: The run, which has ended.
    ///   - last: The end of what it printed, at least ``keptOutputBytes`` of it when there was that much.
    ///   - total: How many bytes it printed.
    func keepLastOutput(of run: AutomationRun, last: Data, total: Int) {
        guard total > Self.keptOutputBytes else { return }
        var kept = last.suffix(Self.keptOutputBytes)
        if let newline = kept.firstIndex(of: UInt8(ascii: "\n")) { kept = kept[kept.index(after: newline)...] }
        let dropped = total - kept.count
        let note = "… the first \(dropped) bytes of this run's output are not kept\n"
        do throws(AutomationStoreError) {
            try AutomationDisk.write(Data(note.utf8) + kept, to: outputFile(of: run), mode: 0o600)
        } catch {
            log.error("A run's output was not cut to its last part", error: error)
        }
    }

    /// Writes the result of a run.
    ///
    /// - Throws: `AutomationStoreError.writeFailed`.
    func writeResult(_ text: String, of run: AutomationRun) throws(AutomationStoreError) {
        try AutomationDisk.write(Data(text.utf8), to: resultFile(of: run), mode: 0o600)
    }

    /// Marks that the agent of a run called an Inbox tool.
    ///
    /// - Throws: `AutomationStoreError.writeFailed`.
    func markReported(_ run: AutomationRun) throws(AutomationStoreError) {
        let marker = folder(of: run).appending(path: Self.reportMarkerName, directoryHint: .notDirectory)
        try AutomationDisk.write(Data(), to: marker, mode: 0o600)
    }

    /// Whether the agent of a run called an Inbox tool.
    func wasReported(_ run: AutomationRun) -> Bool {
        let marker = folder(of: run).appending(path: Self.reportMarkerName, directoryHint: .notDirectory)
        return FileManager.default.fileExists(atPath: marker.path(percentEncoded: false))
    }

    /// Returns the record of a run, wherever it is.
    ///
    /// - Parameter id: The run, from an argument or a request.
    /// - Returns: The record, `nil` when there is none.
    func find(_ id: UUID) -> AutomationRun? {
        automationFolders().lazy.compactMap { folder in
            self.read(folder.appending(path: id.uuidString.lowercased(), directoryHint: .isDirectory))
        }.first { $0.id == id }
    }

    /// Returns an automation's records, newest first; an unreadable one is left out.
    func runs(of automation: UUID) -> [AutomationRun] {
        subfolders(of: folder(of: automation)).compactMap(read).sorted { $0.startedAt > $1.startedAt }
    }

    /// Returns every run recorded as running.
    func running() -> [AutomationRun] {
        automationFolders().flatMap(subfolders(of:)).compactMap(read).filter { $0.status == .running }
    }

    /// Returns whether a run recorded as running holds a session.
    ///
    /// - Parameters:
    ///   - run: The run that began the session.
    ///   - session: The session, when it is known; a later run goes on with it under its own record.
    /// - Returns: True for that run, or for any run with that session.
    func holdsSession(run: UUID?, session: String?) -> Bool {
        running().contains { $0.id == run || ($0.sessionID != nil && $0.sessionID == session) }
    }

    /// Removes the record of a run with all its files.
    func remove(_ run: AutomationRun) {
        do {
            try FileManager.default.removeItem(at: folder(of: run))
        } catch {
            log.error("A run's record was not removed", error: error)
        }
    }

    private func read(_ folder: URL) -> AutomationRun? {
        let file = folder.appending(path: AutomationRun.fileName, directoryHint: .notDirectory)
        return AutomationRecordFile.at(file, versions: RunVersions.self).read().content
    }

    private func automationFolders() -> [URL] {
        subfolders(of: root)
    }

    private func subfolders(of folder: URL) -> [URL] {
        AutomationDisk.names(in: folder).filter { !$0.hasPrefix(".") }.map {
            folder.appending(path: $0, directoryHint: .isDirectory)
        }
    }
}

/// Moves a file to where the machine keeps what was deleted, and says where it went.
package typealias AutomationTrash = @Sendable (URL) throws -> URL

/// The results in the Inbox: `inbox/<item>.json`, written by the window's side, the scheduler and the Inbox tools of
/// runs.
///
/// Every change reads the file anew and replaces it in one step under a short lock, so a seen mark from one side and a
/// run's last numbers from another do not lose each other.
package struct InboxFolder: Sendable {
    /// How many archived items an automation keeps.
    static let keptArchived = 100
    private static let lockAttempts = 100
    private static let itemByteLimit = 8 << 20

    enum ItemVersions: Int, DataFileVersions {
        case v1 = 1

        static let kind = DataFileKind.userData

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1: nil
            }
        }
    }

    /// The folder, for watching.
    let url: URL

    /// The Inbox of the data folder `folder`, for a part of the machine that is not its host, such as a harness.
    package init(folder: URL) {
        self.init(places: AutomationPlaces(folder: folder))
    }

    init(places: AutomationPlaces) {
        url = places.inbox
    }

    private func file(of id: UUID) -> URL {
        url.appending(path: "\(id.uuidString.lowercased()).json", directoryHint: .notDirectory)
    }

    /// Writes an item in one step.
    ///
    /// - Throws: `AutomationStoreError.writeFailed`.
    package func write(_ item: InboxItem) throws(AutomationStoreError) {
        try AutomationDisk.write(item, to: stored(file(of: item.id)))
    }

    /// Returns one item, `nil` when it is missing or unreadable.
    package func item(_ id: UUID) -> InboxItem? {
        read(file(of: id))
    }

    /// Returns every item that can be read, in no order.
    func all() -> [InboxItem] {
        AutomationDisk.names(in: url).filter { !$0.hasPrefix(".") && $0.hasSuffix(".json") }
            .compactMap { read(url.appending(path: $0, directoryHint: .notDirectory)) }
    }

    /// Changes an item in place, after reading it again.
    ///
    /// - Parameters:
    ///   - id: The item.
    ///   - change: What to change; a missing item changes nothing.
    /// - Returns: The item as written, `nil` when it is missing.
    /// - Throws: `AutomationStoreError.writeFailed`.
    @discardableResult
    func update(_ id: UUID, _ change: @Sendable (inout InboxItem) -> Void) async throws(AutomationStoreError)
        -> InboxItem?
    {
        let lock = await takeLock()
        defer { release(lock) }
        guard var item = read(file(of: id), settlingOlder: true) else { return nil }
        change(&item)
        try write(item)
        return item
    }

    /// Removes an item.
    func remove(_ id: UUID) {
        unlink(file(of: id).path(percentEncoded: false))
    }

    /// Moves an item's file to the trash, under the folder's lock: a change on its way would write it back.
    ///
    /// - Parameters:
    ///   - id: The item.
    ///   - trash: Moves a file to the trash and says where it went.
    /// - Returns: Where the trash holds it; `nil` when there was no file.
    /// - Throws: `AutomationStoreError.writeFailed`.
    func trash(_ id: UUID, with trash: AutomationTrash) async throws(AutomationStoreError) -> URL? {
        let lock = await takeLock()
        defer { release(lock) }
        let file = file(of: id)
        guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else { return nil }
        do {
            return try trash(file)
        } catch {
            throw .writeFailed(path: file.path(percentEncoded: false), reason: ErrorText.of(error))
        }
    }

    /// Brings back an item's file ``trash(_:with:)`` moved, unless a file of that item is there again.
    ///
    /// - Parameters:
    ///   - id: The item.
    ///   - trashed: Where the trash holds it.
    /// - Throws: `AutomationStoreError.writeFailed` when the trash no longer holds it.
    func restore(_ id: UUID, from trashed: URL) async throws(AutomationStoreError) {
        let lock = await takeLock()
        defer { release(lock) }
        let file = file(of: id)
        guard !FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else { return }
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: trashed, to: file)
        } catch {
            throw .writeFailed(path: file.path(percentEncoded: false), reason: ErrorText.of(error))
        }
    }

    /// The item in `file`; an older one is set aside only by a change, under the folder's lock: a reader of
    /// another build would carry off an item just written.
    private func read(_ file: URL, settlingOlder: Bool = false) -> InboxItem? {
        let data = AutomationDisk.readRegularFile(atPath: file.path(percentEncoded: false), limit: Self.itemByteLimit)
        guard let data else { return nil }
        let versioned = stored(file)
        let found = versioned.decode(data)
        return (settlingOlder ? versioned.settlingOlder(found) : found).content
    }

    /// An item's file: what is kept beside it is hidden from ``all()``.
    func stored(_ file: URL) -> VersionedFile<InboxItem> {
        AutomationRecordFile.at(file, versions: ItemVersions.self, inElementFolder: true)
    }

    /// Takes the lock of the folder without blocking a thread; after a second without it the change goes on, as a
    /// program holding the lock for that long is not one of Drakkar's.
    private func takeLock() async -> Int32? {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let path = url.appending(path: ".lock", directoryHint: .notDirectory).path(percentEncoded: false)
        let descriptor = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return nil }
        for _ in 0..<Self.lockAttempts {
            if flock(descriptor, LOCK_EX | LOCK_NB) == 0 { return descriptor }
            try? await Task.sleep(for: .milliseconds(10))
        }
        close(descriptor)
        return nil
    }

    private func release(_ descriptor: Int32?) {
        guard let descriptor else { return }
        flock(descriptor, LOCK_UN)
        close(descriptor)
    }
}

/// Keeps what runs leave behind within its limits.
struct AutomationStorageCleaner: Sendable {
    struct GoneSession: Hashable {
        var id: String
        /// The agent of its run; `nil` when no record of the run is left.
        var agent: AgentKind?
    }

    let runs: AutomationRunStore
    let inbox: InboxFolder

    /// Removes an automation's oldest records and archived items beyond their limits.
    ///
    /// - Parameter automation: The automation.
    /// - Returns: The sessions no record or item names any more, for the agent to forget.
    func prune(_ automation: UUID) -> [GoneSession] {
        let allRuns = runs.runs(of: automation)
        let keptRuns = allRuns.prefix(AutomationRunStore.keptRuns)
        let goneRuns = allRuns.dropFirst(AutomationRunStore.keptRuns).filter { $0.status != .running }
        let items = inbox.all().filter { $0.automationID == automation }
        let archived = items.filter { $0.archivedAt != nil }
        let goneItems = archived.sorted(by: Self.goesBefore)
            .prefix(max(0, archived.count - InboxFolder.keptArchived))
        guard !goneRuns.isEmpty || !goneItems.isEmpty else { return [] }

        goneRuns.forEach(runs.remove)
        goneItems.forEach { inbox.remove($0.id) }
        let goneIDs = Set(goneItems.map(\.id))
        var named = Set(keptRuns.compactMap(\.sessionID))
        named.formUnion(items.filter { !goneIDs.contains($0.id) }.compactMap(\.sessionID))
        let agents = Dictionary(
            allRuns.compactMap { run in run.sessionID.map { ($0, run.agent) } },
            uniquingKeysWith: { newer, older in newer ?? older }
        )
        let candidates = goneRuns.compactMap(\.sessionID) + goneItems.compactMap(\.sessionID)
        return Set(candidates).subtracting(named).map { GoneSession(id: $0, agent: agents[$0] ?? nil) }
    }

    /// The order archived items go in beyond the limit: run failures first, as every good run archives them and they
    /// would push the user's results out, then the rest; the longest archived first in each.
    static func goesBefore(_ first: InboxItem, _ second: InboxItem) -> Bool {
        if first.isRunFailure != second.isRunFailure { return first.isRunFailure }
        return (first.archivedAt ?? .distantPast) < (second.archivedAt ?? .distantPast)
    }

    /// Removes what a crashed run left in a folder of files that live as long as their run or call.
    ///
    /// - Parameters:
    ///   - folder: The folder.
    ///   - moment: Only what is older goes; `nil` for everything.
    ///   - kept: The names that stay, of what still lives.
    func removeLeftovers(in folder: URL, olderThan moment: Date?, keeping kept: Set<String> = []) {
        let manager = FileManager.default
        for name in AutomationDisk.names(in: folder) where !kept.contains(name) {
            let item = folder.appending(path: name)
            if let moment {
                let date = try? manager.attributesOfItem(atPath: item.path(percentEncoded: false))[.modificationDate]
                guard let date = date as? Date, date < moment else { continue }
            }
            do {
                try manager.removeItem(at: item)
            } catch {
                runs.log.error("A leftover was not removed", error: error)
            }
        }
    }
}

extension InboxItem {
    /// Whether this is a failure a later run that goes well makes stale: not a task that did not start, which waits
    /// for Run again or Archive.
    var isRunFailure: Bool {
        guard case .failure = kind else { return false }
        return taskRequest == nil
    }
}
