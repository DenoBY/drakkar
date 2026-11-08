import DrakkarModel
import Foundation
import os

private let storageLog = Logger(subsystem: "dev.drakkar", category: "automations")

/// The records of runs: `automation-runs/<automation>/<run>/`, read by anyone and written by the background program.
///
/// `mcp:run` adds its marker and result to a run's folder; `run.json` has one writer.
package struct AutomationRunStore: Sendable {
    /// How many records an automation keeps.
    package static let keptRuns = 100
    /// The name of the full output in a run's folder.
    package static let outputName = "output.log"
    /// The name of the result in a run's folder, which `Run after` gets.
    package static let resultName = "result.md"
    private static let reportMarkerName = "reported"

    /// `automation-runs/`, for watching.
    package let root: URL

    /// Takes the folder in `folder`.
    package init(folder: AppSupportFolder) {
        root = AutomationPlaces(folder: folder).runs
    }

    private func folder(of automation: UUID) -> URL {
        root.appending(path: automation.uuidString.lowercased(), directoryHint: .isDirectory)
    }

    /// Returns the folder of one run's record.
    package func folder(of run: AutomationRun) -> URL {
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
    package func output(of run: AutomationRun) -> Data {
        (try? Data(contentsOf: outputFile(of: run))) ?? Data()
    }

    /// Returns a run's result, `nil` when it has none.
    package func result(of run: AutomationRun) -> String? {
        try? String(contentsOf: resultFile(of: run), encoding: .utf8)
    }

    /// Writes a record atomically.
    ///
    /// - Throws: `PersistenceError.writeFailed`.
    package func write(_ run: AutomationRun) throws(PersistenceError) {
        let file = folder(of: run).appending(path: AutomationRun.fileName, directoryHint: .notDirectory)
        let data: Data
        do {
            data = try run.encoded()
        } catch {
            throw .writeFailed(path: file.path(percentEncoded: false), reason: error.localizedDescription)
        }
        try JSONFile.write(data, to: file, permissions: 0o600)
    }

    /// Creates a run's empty output file, which a reader can follow before the run prints anything.
    ///
    /// - Throws: `PersistenceError.writeFailed`.
    func createOutput(of run: AutomationRun) throws(PersistenceError) {
        try JSONFile.write(Data(), to: outputFile(of: run), permissions: 0o600)
    }

    /// Appends a piece of a run's output.
    func appendOutput(_ data: Data, of run: AutomationRun) {
        let path = outputFile(of: run).path(percentEncoded: false)
        let descriptor = open(path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: data)
        } catch {
            storageLog.error("A run's output was not written: \(ErrorKind.of(error), privacy: .public)")
        }
    }

    /// Writes the result of a run.
    ///
    /// - Throws: `PersistenceError.writeFailed`.
    func writeResult(_ text: String, of run: AutomationRun) throws(PersistenceError) {
        try JSONFile.write(Data(text.utf8), to: resultFile(of: run), permissions: 0o600)
    }

    /// Marks that the agent of a run called an Inbox tool.
    ///
    /// - Throws: `PersistenceError.writeFailed`.
    func markReported(_ run: AutomationRun) throws(PersistenceError) {
        let marker = folder(of: run).appending(path: Self.reportMarkerName, directoryHint: .notDirectory)
        try JSONFile.write(Data(), to: marker, permissions: 0o600)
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
    package func find(_ id: UUID) -> AutomationRun? {
        automationFolders().lazy.compactMap { folder in
            self.read(folder.appending(path: id.uuidString.lowercased(), directoryHint: .isDirectory))
        }.first { $0.id == id }
    }

    /// Returns an automation's records, newest first; an unreadable one is left out.
    package func runs(of automation: UUID) -> [AutomationRun] {
        runFolders(in: folder(of: automation)).compactMap(read).sorted { $0.startedAt > $1.startedAt }
    }

    /// Returns every run recorded as running.
    package func running() -> [AutomationRun] {
        automationFolders().flatMap(runFolders(in:)).compactMap(read).filter { $0.status == .running }
    }

    /// Returns whether a run recorded as running holds a session.
    ///
    /// - Parameters:
    ///   - run: The run that began the session.
    ///   - session: The session, when it is known; a later run goes on with it under its own record.
    /// - Returns: True for that run, or for any run with that session.
    package func holdsSession(run: UUID?, session: String?) -> Bool {
        running().contains { $0.id == run || ($0.sessionID != nil && $0.sessionID == session) }
    }

    /// Removes the record of a run with all its files.
    func remove(_ run: AutomationRun) {
        do {
            try FileManager.default.removeItem(at: folder(of: run))
        } catch {
            storageLog.error("A run's record was not removed: \(ErrorKind.of(error), privacy: .public)")
        }
    }

    private func read(_ folder: URL) -> AutomationRun? {
        let file = folder.appending(path: AutomationRun.fileName, directoryHint: .notDirectory)
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? AutomationRun.parse(data)
    }

    private func automationFolders() -> [URL] {
        subfolders(of: root)
    }

    private func runFolders(in folder: URL) -> [URL] {
        subfolders(of: folder)
    }

    private func subfolders(of folder: URL) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        return names.filter { !$0.hasPrefix(".") }.map { folder.appending(path: $0, directoryHint: .isDirectory) }
    }
}

/// The results in the Inbox: `inbox/<item>.json`, written by the app, the background program and `mcp:run`.
///
/// Every change reads the file anew and replaces it atomically under a short lock, so a seen mark from the app and
/// a run's last numbers from the background program do not lose each other.
package struct InboxFolder: Sendable {
    /// How many archived items an automation keeps.
    package static let keptArchived = 100
    private static let lockAttempts = 100
    private static let itemByteLimit = 8 << 20

    /// The folder, for watching.
    package let url: URL

    /// Takes the folder in `folder`.
    package init(folder: AppSupportFolder) {
        url = AutomationPlaces(folder: folder).inbox
    }

    private func file(of id: UUID) -> URL {
        url.appending(path: "\(id.uuidString.lowercased()).json", directoryHint: .notDirectory)
    }

    /// Writes an item atomically.
    ///
    /// - Throws: `PersistenceError.writeFailed`.
    package func write(_ item: InboxItem) throws(PersistenceError) {
        let file = file(of: item.id)
        let data: Data
        do {
            data = try item.encoded()
        } catch {
            throw .writeFailed(path: file.path(percentEncoded: false), reason: error.localizedDescription)
        }
        try JSONFile.write(data, to: file, permissions: 0o600)
    }

    /// Returns one item, `nil` when it is missing or unreadable.
    package func item(_ id: UUID) -> InboxItem? {
        read(file(of: id))
    }

    /// Returns every item that can be read, in no order.
    package func all() -> [InboxItem] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: url.path(percentEncoded: false))) ?? []
        return names.filter { !$0.hasPrefix(".") && $0.hasSuffix(".json") }
            .compactMap { read(url.appending(path: $0, directoryHint: .notDirectory)) }
    }

    /// Changes an item in place, after reading it again.
    ///
    /// - Parameters:
    ///   - id: The item.
    ///   - change: What to change; a missing item changes nothing.
    /// - Throws: `PersistenceError.writeFailed`.
    package func update(_ id: UUID, _ change: @Sendable (inout InboxItem) -> Void) async throws(PersistenceError) {
        let lock = await takeLock()
        defer { release(lock) }
        guard var item = item(id) else { return }
        change(&item)
        try write(item)
    }

    /// Removes an item.
    package func remove(_ id: UUID) {
        unlink(file(of: id).path(percentEncoded: false))
    }

    /// Moves an item's file to the Trash, under the folder's lock: a change on its way would write it back.
    ///
    /// - Parameters:
    ///   - id: The item.
    ///   - trash: Moves a file to the Trash and says where it went.
    /// - Returns: Where the Trash holds it; `nil` when there was no file.
    /// - Throws: `PersistenceError.writeFailed`.
    package func trash(_ id: UUID, with trash: FlowTrash) async throws(PersistenceError) -> URL? {
        let lock = await takeLock()
        defer { release(lock) }
        let file = file(of: id)
        guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else { return nil }
        do {
            return try trash(file)
        } catch {
            throw .writeFailed(path: file.path(percentEncoded: false), reason: error.localizedDescription)
        }
    }

    /// Brings back an item's file ``trash(_:with:)`` moved, unless a file of that item is there again.
    ///
    /// - Parameters:
    ///   - id: The item.
    ///   - trashed: Where the Trash holds it.
    /// - Throws: `PersistenceError.writeFailed` when the Trash no longer holds it.
    package func restore(_ id: UUID, from trashed: URL) async throws(PersistenceError) {
        let lock = await takeLock()
        defer { release(lock) }
        let file = file(of: id)
        guard !FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else { return }
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: trashed, to: file)
        } catch {
            throw .writeFailed(path: file.path(percentEncoded: false), reason: error.localizedDescription)
        }
    }

    private func read(_ file: URL) -> InboxItem? {
        let data = AutomationRequestFolder.readRegularFile(
            atPath: file.path(percentEncoded: false),
            limit: Self.itemByteLimit
        )
        guard let data else { return nil }
        return try? InboxItem.parse(data)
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

extension InboxItem {
    /// Whether this is a failure a later run that goes well makes stale: not a task that did not start, which
    /// waits for Run again or Archive.
    var isRunFailure: Bool {
        guard case .failure = kind else { return false }
        return taskRequest == nil
    }
}

/// Keeps what runs leave behind within its limits.
struct AutomationStorageCleaner: Sendable {
    let runs: AutomationRunStore
    let inbox: InboxFolder

    /// Removes an automation's oldest records and archived items beyond their limits.
    ///
    /// - Parameter automation: The automation.
    /// - Returns: The sessions no record or item names any more, for the agent to forget.
    func prune(_ automation: UUID) -> Set<String> {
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
        let candidates = goneRuns.compactMap(\.sessionID) + goneItems.compactMap(\.sessionID)
        return Set(candidates).subtracting(named)
    }

    /// The order archived items go in beyond the limit: run failures first, as every good run archives them and
    /// they would push the user's results out, then the rest; the longest archived first in each.
    private static func goesBefore(_ first: InboxItem, _ second: InboxItem) -> Bool {
        if first.isRunFailure != second.isRunFailure { return first.isRunFailure }
        return (first.archivedAt ?? .distantPast) < (second.archivedAt ?? .distantPast)
    }

    /// Removes what a crashed copy left in a folder of files that live as long as their run or call.
    ///
    /// - Parameters:
    ///   - folder: The folder.
    ///   - moment: Only what is older goes; `nil` for everything.
    func removeLeftovers(in folder: URL, olderThan moment: Date?) {
        let manager = FileManager.default
        let names = (try? manager.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        for name in names {
            let item = folder.appending(path: name)
            if let moment {
                let date = try? manager.attributesOfItem(atPath: item.path(percentEncoded: false))[.modificationDate]
                guard let date = date as? Date, date < moment else { continue }
            }
            do {
                try manager.removeItem(at: item)
            } catch {
                storageLog.error("A leftover was not removed: \(ErrorKind.of(error), privacy: .public)")
            }
        }
    }
}
