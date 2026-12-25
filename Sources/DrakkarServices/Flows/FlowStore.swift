import DrakkarCore
import DrakkarLocalFiles
import DrakkarModel
import Foundation

/// An earlier text of a line or of a file of its folder, kept in the flow history.
package struct FlowLineVersion: Sendable, Hashable {
    /// The version's name in the history: when the text was replaced, `yyyyMMdd-HHmmss-SSS` in UTC.
    package var stamp: String
    package var text: String
    /// Who wrote the text; `nil` for a version kept before Drakkar noted it.
    package var changedBy: FlowVersionAuthor?

    package init(stamp: String, text: String, changedBy: FlowVersionAuthor? = nil) {
        self.stamp = stamp
        self.text = text
        self.changedBy = changedBy
    }
}

/// A line ``FlowStore/deleteLine(_:in:)`` removed, for its Undo.
package struct FlowRemovedLine: Sendable, Hashable {
    package var flow: String
    package var place: FlowPlace
    /// The line as it was on disk; `nil` when its file did not read.
    package var line: FlowLine?
    /// What `flow.json` said of it, `nil` when it did not name it.
    package var item: FlowManifest.Item?
    /// Its place in the order of `flow.json`.
    package var index: Int
    /// Whether it waited for Allow then.
    package var wasWaiting: Bool
    package var request: FlowRequest?
    /// The bytes of a line that is one file; `nil` for a folder.
    package var text: Data?
    /// The folder's name in the line's history, `.files-<stamp>`; `nil` for a line that is one file.
    package var keptFolder: String?

    package var id: String { place.path }

    package init(
        flow: String,
        place: FlowPlace,
        line: FlowLine?,
        item: FlowManifest.Item? = nil,
        index: Int,
        wasWaiting: Bool,
        request: FlowRequest? = nil,
        text: Data? = nil,
        keptFolder: String? = nil
    ) {
        self.flow = flow
        self.place = place
        self.line = line
        self.item = item
        self.index = index
        self.wasWaiting = wasWaiting
        self.request = request
        self.text = text
        self.keptFolder = keptFolder
    }
}

/// A group ``FlowStore/deleteGroup(_:in:keepLines:)`` removed, for its Undo.
package struct FlowRemovedGroup: Sendable, Hashable {
    /// A line of the group as it was.
    package struct Member: Sendable, Hashable {
        package var id: String
        package var enabled: Bool

        package init(id: String, enabled: Bool) {
            self.id = id
            self.enabled = enabled
        }
    }

    package var flow: String
    package var group: FlowGroup
    /// Its place among the groups of `flow.json`.
    package var index: Int
    /// Its lines; for a group deleted with its lines, none come back.
    package var members: [Member]

    package init(flow: String, group: FlowGroup, index: Int, members: [Member]) {
        self.flow = flow
        self.group = group
        self.index = index
        self.members = members
    }
}

/// A file of a line's folder moved to the Trash, for its Undo.
package struct FlowTrashedFile: Sendable, Hashable {
    package var flow: String
    package var line: String
    /// Its path in the line's folder.
    package var path: String
    /// Where the Trash put it.
    package var trashed: URL
    /// The SHA-256 of its bytes and its execute bit as they went: a file changed in the Trash
    /// comes back waiting for Allow.
    package var digest: String
    package var executable: Bool
    /// Whether the line waited for Allow just before: Undo never allows what it waited on.
    package var wasWaiting: Bool

    package init(
        flow: String,
        line: String,
        path: String,
        trashed: URL,
        digest: String,
        executable: Bool,
        wasWaiting: Bool
    ) {
        self.flow = flow
        self.line = line
        self.path = path
        self.trashed = trashed
        self.digest = digest
        self.executable = executable
        self.wasWaiting = wasWaiting
    }
}

package struct FlowExport: Sendable, Hashable {
    package var folder: URL
    /// What stayed out of it, by path in the flow's folder.
    package var leftOut: [String]

    package init(folder: URL, leftOut: [String] = []) {
        self.folder = folder
        self.leftOut = leftOut
    }
}

package struct FlowImport: Sendable, Hashable {
    package var slug: String
    /// What did not come along, by path in the folder.
    package var leftOut: [String]

    package init(slug: String, leftOut: [String] = []) {
        self.slug = slug
        self.leftOut = leftOut
    }
}

/// Moves an item to the Trash and returns where it went.
package typealias FlowTrash = @Sendable (URL) throws -> URL

/// Keeps flows as files and streams them as they change, by Drakkar or by hand.
package protocol FlowStore: Sendable {
    /// Reads every flow, creating the empty `Default` flow when there is none yet.
    func load() async -> FlowSnapshot

    /// Streams the flows every time they change, starting with the current ones.
    ///
    /// Edits made outside Drakkar come through the file watcher. The stream ends when the
    /// iteration ends.
    func snapshots() async -> AsyncStream<FlowSnapshot>

    /// Writes the text of `line` and what `flow.json` says of it into `flow`, adding it at the end when it is new.
    ///
    /// The text it replaces goes to the line's history first, with who wrote it. A new line that is a folder gets its
    /// ``FlowLine/files`` too; saving an existing one leaves the files next to its text as they are on disk: the file
    /// methods below change them, each with its own history.
    ///
    /// - Parameters:
    ///   - line: The line to save.
    ///   - flow: The flow's slug.
    ///   - approvedByUser: True only for a save the user made in Drakkar's own interface: a line
    ///     that runs something is then allowed to run as saved. Any other save leaves a changed one waiting for Allow.
    ///   - author: Who made the save, an agent's tool call, remembered for a text left
    ///     waiting for Allow so the page can name it; `nil` for the user. Any line of the flow an
    ///     agent's save makes work or armed (turned on, added back, taken out of a group that is off,
    ///     turned on or moved inside groups that are off) waits for Allow again, so turning its group on later does not
    ///     run it.
    /// - Throws: `FlowStoreError`.
    func saveLine(_ line: FlowLine, in flow: String, approvedByUser: Bool, changedBy author: FlowChange?)
        async throws(FlowStoreError)

    /// Allows line `id` of `flow` to run, the user's Allow, only if it still runs what `shown` runs.
    ///
    /// - Parameters:
    ///   - id: The line.
    ///   - flow: The flow's slug.
    ///   - shown: The line as the user saw it when clicking Allow.
    /// - Throws: `FlowStoreError.changedSince` when what the line runs changed after it was shown,
    ///   so an Allow never approves a command the user did not see.
    func approveLine(_ id: String, in flow: String, as shown: FlowLine) async throws(FlowStoreError)

    /// Keeps an agent's request for the user's Allow: a line the flow has stays as it is, a new one is written and
    /// does not work.
    ///
    /// - Throws: `FlowStoreError`; `noSuchLine` when the flow lacks the line the request changes.
    func ask(_ request: FlowRequest) async throws(FlowStoreError)

    /// Makes the change `shown` asks for, the user's Allow.
    ///
    /// - Throws: `FlowStoreError.changedSince` when the request or the line changed after it was shown.
    func allowRequest(_ shown: FlowRequest, over line: FlowLine) async throws(FlowStoreError)

    /// Forgets the request `shown`: the line stays as it is, one the agent added goes.
    ///
    /// - Throws: `FlowStoreError.changedSince` when another request took its place after it was shown.
    func declineRequest(_ shown: FlowRequest) async throws(FlowStoreError)

    /// Removes the line `id` from `flow`; its last text goes to the history. A folder is moved whole into the history,
    /// its text also kept there as a version; the versions of its other files stay.
    ///
    /// - Returns: What ``restoreLine(_:approvedByUser:)`` brings back.
    /// - Throws: `FlowStoreError`.
    @discardableResult
    func deleteLine(_ id: String, in flow: String) async throws(FlowStoreError) -> FlowRemovedLine

    /// Puts a deleted line back where it was in its flow; a folder comes back whole from the history.
    ///
    /// - Parameters:
    ///   - removed: What ``deleteLine(_:in:)`` returned.
    ///   - approvedByUser: The user's Undo allows the line, as Revert does (`FlowsPage.revertApproves`);
    ///     it is allowed only if it still runs what it ran when deleted, otherwise it waits for
    ///     Allow, changed outside Drakkar.
    /// - Throws: `FlowStoreError`; `changedSince` when the flow has a line with its id again or the
    ///   kept folder is gone.
    func restoreLine(_ removed: FlowRemovedLine, approvedByUser: Bool) async throws(FlowStoreError)

    /// Writes `group` into the `flow.json` of `flow`, adding it at the end when it is new.
    ///
    /// - Parameters:
    ///   - group: The group; its id stays when it is renamed, its name must not be empty.
    ///   - flow: The flow's slug.
    ///   - author: Who made the change, `nil` for the user. A line an agent's change makes work
    ///     waits for the user's Allow again, even if its text was allowed before.
    /// - Throws: `FlowStoreError`.
    func saveGroup(_ group: FlowGroup, in flow: String, changedBy author: FlowChange?) async throws(FlowStoreError)

    /// Removes group `id` from `flow`, with its lines or leaving them out of any group.
    ///
    /// - Parameters:
    ///   - id: The group.
    ///   - flow: The flow's slug.
    ///   - keepLines: `true` ungroups: the lines stay, and the lines of a group that is off are turned off so nothing
    ///     starts working. `false` deletes the lines too, each into its history.
    /// - Returns: What ``restoreGroup(_:)`` brings back.
    /// - Throws: `FlowStoreError`; `noSuchLine` when the group is not in `flow.json`.
    @discardableResult
    func deleteGroup(_ id: String, in flow: String, keepLines: Bool) async throws(FlowStoreError) -> FlowRemovedGroup

    /// Puts a deleted group back at its place in `flow.json`, its lines that are still in the flow
    /// back in it, each with the switch it had; no Allow changes.
    ///
    /// - Throws: `FlowStoreError`; `changedSince` when the flow has a group with its id again.
    func restoreGroup(_ removed: FlowRemovedGroup) async throws(FlowStoreError)

    /// Writes `data` over the file `path` of the folder of `shown`, keeping the bytes it
    /// replaces in the file's history.
    ///
    /// The file methods change only a folder that is there, never making it again, and
    /// approve as the user's save of the line does, but only the line as shown: they allow what it
    /// runs once changed only when, just before the write, it ran what `shown` runs and did not wait
    /// for Allow; otherwise it waits, changed outside Drakkar.
    ///
    /// - Parameters:
    ///   - path: The file's path in the folder, such as `scripts/collect.sh`.
    ///   - data: Its new bytes.
    ///   - shown: The line as the user saw it.
    ///   - flow: The flow's slug.
    ///   - approvedByUser: `false` for a version brought back from History: then the line runs only
    ///     if exactly that was allowed before.
    /// - Throws: `FlowStoreError`; `noSuchLine` when the folder is gone, `noSuchFile`.
    func saveFile(_ path: String, data: Data, of shown: FlowLine, in flow: String, approvedByUser: Bool)
        async throws(FlowStoreError)

    /// Adds the file `path` with `data` to the folder of `shown`; approves as
    /// ``saveFile(_:data:of:in:approvedByUser:)`` does for the user.
    ///
    /// - Throws: `FlowStoreError`; `invalidFilePath`, `fileTaken`, `noSuchLine`.
    func createFile(_ path: String, data: Data, of shown: FlowLine, in flow: String) async throws(FlowStoreError)

    /// Renames the file `path` of the folder of `shown` to `newPath`, its history with it;
    /// approves as ``saveFile(_:data:of:in:approvedByUser:)`` does for the user.
    ///
    /// - Throws: `FlowStoreError`; `invalidFilePath`, `fileTaken`, `noSuchFile`, `noSuchLine`.
    func renameFile(_ path: String, to newPath: String, of shown: FlowLine, in flow: String)
        async throws(FlowStoreError)

    /// Moves the file `path` of the folder of `shown` to the Trash; approves as
    /// ``saveFile(_:data:of:in:approvedByUser:)`` does for the user. Its history stays.
    ///
    /// - Returns: What ``restoreFile(_:of:)`` brings back.
    /// - Throws: `FlowStoreError`; `writeFailed` when the Trash refuses it, and then nothing is deleted.
    func deleteFile(_ path: String, of shown: FlowLine, in flow: String) async throws(FlowStoreError)
        -> FlowTrashedFile

    /// Moves a file ``deleteFile(_:of:in:)`` put in the Trash back into the folder of
    /// `shown`; approves as ``saveFile(_:data:of:in:approvedByUser:)`` does for the user, unless
    /// the file changed in the Trash.
    ///
    /// - Throws: `FlowStoreError`; `fileTaken`, `noSuchLine`; `changedSince` when the Trash no
    ///   longer holds it as a file.
    func restoreFile(_ trashed: FlowTrashedFile, of shown: FlowLine) async throws(FlowStoreError)

    /// Creates an empty flow.
    ///
    /// - Parameters:
    ///   - name: The flow's name.
    ///   - reserved: Slugs the new one must not take besides the flows' own, such as one a project
    ///     still names after its flow was deleted by hand.
    /// - Returns: The new flow's slug, made from `name`.
    /// - Throws: `FlowStoreError`.
    func createFlow(named name: String, avoiding reserved: Set<String>) async throws(FlowStoreError) -> String

    /// Changes the name of `flow`; its slug stays, so projects and settings keep pointing at it.
    ///
    /// - Throws: `FlowStoreError`.
    func renameFlow(_ flow: String, to name: String) async throws(FlowStoreError)

    /// Copies `flow` with all its lines and their files under a new name.
    ///
    /// - Parameters:
    ///   - flow: The slug of the flow to copy.
    ///   - name: The copy's name.
    ///   - reserved: Slugs the copy must not take besides the flows' own, as for ``createFlow(named:avoiding:)``.
    /// - Returns: The copy's slug.
    /// - Throws: `FlowStoreError`.
    func duplicateFlow(_ flow: String, named name: String, avoiding reserved: Set<String>) async throws(FlowStoreError)
        -> String

    /// Writes `flow` as a folder of its own inside `folder`, for another Mac or a colleague: its files as they are,
    /// without links, hidden files and the lines an agent added that the user has not answered.
    ///
    /// Nothing already there is written over: a taken name gets a number.
    ///
    /// - Throws: `FlowStoreError`.
    func exportFlow(_ flow: String, into folder: URL) async throws(FlowStoreError) -> FlowExport

    /// Copies the flow in `folder`, which came from elsewhere, under a name no flow has.
    ///
    /// What runs something waits for Allow, even a text allowed before under the same names.
    ///
    /// - Parameters:
    ///   - folder: The flow's folder; nothing in it is written.
    ///   - reserved: Slugs the flow must not take besides the flows' own, as for ``createFlow(named:avoiding:)``.
    /// - Returns: The copy, and what did not come along.
    /// - Throws: `FlowStoreError`; `notImportable` for a folder that is no flow, or that holds a symlink or more than a
    ///   flow does.
    func importFlow(from folder: URL, avoiding reserved: Set<String>) async throws(FlowStoreError) -> FlowImport

    /// Removes `flow`; its folder goes to the history whole, the text of every line and `flow.json` also as versions.
    ///
    /// - Throws: `FlowStoreError`.
    func deleteFlow(_ flow: String) async throws(FlowStoreError)

    /// Earlier texts of line `id` in `flow`, newest first.
    func history(of id: String, in flow: String) async -> [FlowLineVersion]

    /// Earlier texts of the file `path` of line `id` in `flow`, newest first; at most
    /// ``FileFlowStore/historyLimit``, apart from the line's own.
    func history(ofFile path: String, line id: String, in flow: String) async -> [FlowLineVersion]
}

extension FlowStore {
    /// Writes `line` into `flow` for the user, not for an agent.
    ///
    /// - Throws: `FlowStoreError`.
    package func saveLine(_ line: FlowLine, in flow: String, approvedByUser: Bool) async throws(FlowStoreError) {
        try await saveLine(line, in: flow, approvedByUser: approvedByUser, changedBy: nil)
    }
}

/// `FlowStore` on `flows/` in Drakkar's Application Support folder, with history in `flow-history/`.
///
/// History lives outside `flows/` so the folder can be kept in dotfiles without it.
package actor FileFlowStore: FlowStore {
    static let log = DrakkarLog(.flows)
    private static let watchLatency = Duration.milliseconds(200)

    /// Name of the flows folder in the Application Support folder.
    package static let folderName = "flows"
    /// Name of the history folder in the Application Support folder.
    package static let historyFolderName = "flow-history"
    /// Versions kept per line.
    package static let historyLimit = FlowHistory.versionLimit

    let folder: AppSupportFolder
    let root: URL
    let history: FlowHistory
    private let watcher: any FileWatcher
    /// `nil` refuses to delete a file of a line's folder: it goes only to the Trash.
    let trash: FlowTrash?
    var snapshot: FlowSnapshot?
    /// The flows as this store knows them, by slug: the last read plus its own changes since.
    ///
    /// A line that works on disk but not here started working without the store, so its Allow is
    /// withdrawn.
    var known: [String: Flow] = [:]
    /// SHA-256 of what this store last wrote at each `<flow>/<file>`, `nil` once it removed the file.
    var ownWrites: [String: String?] = [:]
    private var listeners: [UUID: AsyncStream<FlowSnapshot>.Continuation] = [:]
    private var watch: Task<Void, Never>?
    /// Read with the first snapshot.
    var approvals: FlowApprovals?
    /// Read with the first snapshot.
    var requests: AgentRequests<FlowLineChange>?
    /// What `flow-activity.json` holds, as last written.
    private var activity: FlowActivity?
    /// The agents a flow may have a folder for.
    let agents: [AgentKind]
    /// The words no flow, line or group name may start with: those the agents reserve in their plugins.
    let reservedNames: [String]
    /// Takes flows of the format before over; `nil` leaves them as they are, reported.
    let oldFlows: (any OldFlows)?
    /// What the agents run by themselves as they load a file, which approvals ask Allow for.
    let loading: any FlowLoadCommands

    /// Creates a store; nothing is read until the first `load()`.
    ///
    /// - Parameters:
    ///   - folder: Drakkar's Application Support folder; approvals are in its `flow-approvals.json`.
    ///   - watcher: Watches `flows/` for edits made outside Drakkar.
    ///   - oldFlows: Takes flows of the format before over.
    ///   - now: The clock that names history files; replaced in tests.
    ///   - trash: Moves a deleted file of a line's folder to the Trash, ``systemTrash`` in the app; a
    ///     fake in tests; `nil` refuses to delete one.
    ///   - agents: The agents that run flows.
    package init(
        folder: AppSupportFolder,
        watcher: any FileWatcher,
        oldFlows: (any OldFlows)?,
        now: @escaping @Sendable () -> Date = Date.init,
        trash: FlowTrash? = nil,
        agents: AgentDefinitions = .known
    ) {
        self.agents = agents.flowAgents
        reservedNames = agents.reservedFlowNames
        loading = agents.flowLoadCommands
        self.oldFlows = oldFlows
        self.folder = folder
        root = folder.url.appending(path: Self.folderName, directoryHint: .isDirectory)
        history = FlowHistory(
            root: folder.url.appending(path: Self.historyFolderName, directoryHint: .isDirectory),
            now: now
        )
        self.watcher = watcher
        self.trash = trash
    }

    /// The Finder's Trash of the item's volume.
    package static let systemTrash: FlowTrash = { item in
        var result: NSURL?
        try FileManager.default.trashItem(at: item, resultingItemURL: &result)
        guard let result else { throw CocoaError(.fileNoSuchFile) }
        return result as URL
    }

    /// A Trash of its own, the folder `bin`, for a harness or scenario: they never touch the user's.
    package static func trash(into bin: URL) -> FlowTrash {
        { item in
            let target = bin.appending(path: "\(UUID().uuidString)-\(item.lastPathComponent)")
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: item, to: target)
            return target
        }
    }

    package func load() -> FlowSnapshot {
        if let snapshot {
            return snapshot
        }
        settleLeftFolders()
        createFirstFlowIfNeeded()
        let (flows, issues) = readFlows()
        // Lines turned on while Drakkar was not running: what it knew then is in flow-activity.json.
        if let last = FlowActivity.read(folder: folder) {
            activity = last
            withdrawAllowOfOutsideChanges(to: flows) { last.newlyWorking(in: $0) }
        }
        known = Self.bySlug(flows)
        remember(flows)
        let loaded = makeSnapshot(flows: flows, issues: issues)
        snapshot = loaded
        return loaded
    }

    package func snapshots() -> AsyncStream<FlowSnapshot> {
        let (stream, continuation) = AsyncStream.makeStream(of: FlowSnapshot.self, bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        listeners[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeListener(id) }
        }
        continuation.yield(load())
        startWatching()
        return stream
    }

    /// Reads the folder again and tells listeners when something changed.
    ///
    /// Whatever differs from ``known`` came from outside this store, so a line it makes work waits
    /// for Allow; comparing on every read, not only on the watcher's, keeps an edit that lands
    /// next to the store's own write, in the same file or the same 200 ms, from slipping through.
    func refresh() {
        let (flows, issues) = readFlows()
        withdrawAllowOfOutsideChanges(to: flows) { [known] flow in
            flow.needsAllowAgain(from: known[flow.slug] ?? Flow(slug: flow.slug, name: flow.name))
        }
        markOutsideEdits(to: flows)
        known = Self.bySlug(flows)
        remember(flows)
        let fresh = makeSnapshot(flows: flows, issues: issues)
        guard fresh != snapshot else { return }
        snapshot = fresh
        for listener in listeners.values {
            listener.yield(fresh)
        }
    }

    // MARK: - Watching

    private func startWatching() {
        guard watch == nil else { return }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let changes = watcher.changes(under: root, latency: Self.watchLatency)
        watch = Task { [weak self] in
            for await batch in changes {
                await self?.handle(batch)
            }
        }
    }

    private func removeListener(_ id: UUID) {
        listeners[id] = nil
        if listeners.isEmpty {
            watch?.cancel()
            watch = nil
        }
    }

    private func handle(_ batch: [FileEvent]) {
        guard batch.contains(where: isOutsideChange) else { return }
        refresh()
    }

    /// Keeps which lines of `flows` work in `flow-activity.json`, for the next launch to compare with.
    private func remember(_ flows: [Flow]) {
        let now = FlowActivity(flows: flows)
        guard now != activity else { return }
        do {
            try now.write(folder: folder)
            activity = now
        } catch {
            Self.log.error("Keeping the flow activity failed", error: error)
        }
    }

    /// Whether `event` may change a flow: not a hidden or temporary file, not this store's own write.
    private func isOutsideChange(_ event: FileEvent) -> Bool {
        if event.flags.contains(.mustRescan) {
            return true
        }
        guard let parts = relativeParts(of: event.path) else { return true }
        if parts.contains(where: { $0.hasPrefix(".") }) || parts.last?.hasSuffix(".tmp") == true {
            return false
        }
        // A file inside a line's folder is part of that line.
        guard parts.count >= 2, !event.flags.contains(.isDirectory) else { return true }
        let path = parts.joined(separator: "/")
        guard let expected = ownWrites[path] else { return true }
        let data = try? Data(contentsOf: root.appending(path: path, directoryHint: .notDirectory))
        return data.map(\.sha256Hex) != expected
    }

    /// Components of `path` below the flows folder; `nil` when it is not inside it.
    private func relativeParts(of path: String) -> [String]? {
        // FSEvents reports real paths, such as /private/var for /var.
        for base in [PathKey.plain(root), PathKey.real(root), PathKey.normalized(root)]
        where PathKey.isStrictlyInside(path, base) {
            return PathKey.relative(path, to: base)?.split(separator: "/").map(String.init)
        }
        return nil
    }
}
