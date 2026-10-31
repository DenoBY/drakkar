import CryptoKit
import DrakkarCore
import Foundation
import os

/// Why a flow change could not be made.
package enum FlowStoreError: Error, Sendable, Hashable {
    case noSuchFlow(String)
    /// No line, or for a set change no set, with that id.
    case noSuchLine(flow: String, line: String)
    /// A line or set id that is not a valid ``FlowSlug``.
    case invalidLineID(String)
    /// A flow name that is empty after trimming.
    case emptyName
    /// The flow's `flow.json` cannot be read, or has a set that cannot; the flow is not changed
    /// until it is fixed, so a hand edit in it is never overwritten.
    case brokenManifest(flow: String)
    case writeFailed(path: String, reason: String)
    /// The line, or the flow when `line` is `nil`, is no longer what the user was shown: an Allow
    /// or an Undo would act on something else.
    case changedSince(flow: String, line: String?)
    /// A path a file of a skill folder cannot have: absolute, climbing out with `..`, hidden,
    /// `SKILL.md` in any case, or through a symlink.
    case invalidFilePath(String)
    /// A path already taken in the skill folder, in any case.
    case fileTaken(String)
    /// No file `path` next to the `SKILL.md` of skill `line`.
    case noSuchFile(flow: String, line: String, path: String)
}

/// An earlier text of a line file or of a file of a skill folder, kept in the flow history.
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
    package var id: String
    /// The line as it was on disk; `nil` when its file did not read.
    package var line: FlowLine?
    /// Its place in the order of `flow.json`.
    package var index: Int
    /// Whether it waited for Allow then.
    package var wasWaiting: Bool
    /// The bytes of a line file; `nil` for a skill folder.
    package var text: Data?
    /// The skill folder's name in the line's history, `.files-<stamp>`; `nil` for a line file.
    package var keptFolder: String?

    package init(
        flow: String,
        id: String,
        line: FlowLine?,
        index: Int,
        wasWaiting: Bool,
        text: Data? = nil,
        keptFolder: String? = nil
    ) {
        self.flow = flow
        self.id = id
        self.line = line
        self.index = index
        self.wasWaiting = wasWaiting
        self.text = text
        self.keptFolder = keptFolder
    }
}

/// A set ``FlowStore/deleteSet(_:in:keepLines:)`` removed, for its Undo.
package struct FlowRemovedSet: Sendable, Hashable {
    /// A line of the set as it was.
    package struct Member: Sendable, Hashable {
        package var id: String
        /// Its own `set` key: a role's "when the role finishes" line has none and follows its role.
        package var set: String?
        package var enabled: Bool

        package init(id: String, set: String?, enabled: Bool) {
            self.id = id
            self.set = set
            self.enabled = enabled
        }
    }

    package var flow: String
    package var set: FlowSet
    /// Its place among the sets of `flow.json`.
    package var index: Int
    /// Its lines; for a set deleted with its lines, none come back.
    package var members: [Member]

    package init(flow: String, set: FlowSet, index: Int, members: [Member]) {
        self.flow = flow
        self.set = set
        self.index = index
        self.members = members
    }
}

/// A file of a skill folder moved to the Trash, for its Undo.
package struct FlowTrashedFile: Sendable, Hashable {
    package var flow: String
    package var line: String
    /// Its path in the skill folder.
    package var path: String
    /// Where the Trash put it.
    package var trashed: URL
    /// The SHA-256 of its bytes and its execute bit as they went: a file changed in the Trash
    /// comes back waiting for Allow.
    package var digest: String
    package var executable: Bool
    /// Whether the skill waited for Allow just before: Undo never allows what it waited on.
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

    /// Writes `line` to its file in `flow`, adding it at the end of the flow when it is new.
    ///
    /// The file, or skill folder, is in the folder of the line's set, the flow's root for none: a
    /// line whose set changed moves there first, and so do the "when the role finishes" lines of a
    /// role. The text it replaces goes to the line's history first, with who wrote it. A new skill
    /// becomes a folder with `SKILL.md` and the skill's ``FlowSkill/files``; saving an existing
    /// skill writes only its `SKILL.md`, the files next to it stay as they are on disk: the
    /// skill-file methods below change them, each with its own history.
    ///
    /// - Parameters:
    ///   - line: The line to save.
    ///   - flow: The flow's slug.
    ///   - approvedByUser: True only for a save the user made in Drakkar's own interface: a line
    ///     that runs something is then allowed to run as saved. Any other save leaves a changed
    ///     command waiting for Allow.
    ///   - author: Who made the save, an agent's tool call or an import, remembered for a text left
    ///     waiting for Allow so the page can name it; `nil` for the user. Any line of the flow an
    ///     agent's save makes work or armed (turned on, added back, taken out of a set that is off,
    ///     turned on or moved inside sets that are off, a role whose "when the role finishes" line
    ///     then works) waits for Allow again, so turning its set on later does not run it.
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

    /// Removes the line `id` from `flow`; its last text goes to the history. A skill folder is
    /// moved whole into the history, its `SKILL.md` also kept there as a version; the versions of
    /// its other files stay.
    ///
    /// - Returns: What ``restoreLine(_:approvedByUser:)`` brings back.
    /// - Throws: `FlowStoreError`.
    @discardableResult
    func deleteLine(_ id: String, in flow: String) async throws(FlowStoreError) -> FlowRemovedLine

    /// Puts a deleted line back at its place in the order of its flow, in the folder of its set; a
    /// skill comes back as the whole folder kept in the history.
    ///
    /// - Parameters:
    ///   - removed: What ``deleteLine(_:in:)`` returned.
    ///   - approvedByUser: The user's Undo allows the line, as Revert does (`FlowsPage.revertApproves`);
    ///     it is allowed only if it still runs what it ran when deleted, otherwise it waits for
    ///     Allow, changed outside Drakkar.
    /// - Throws: `FlowStoreError`; `changedSince` when the flow has a line with its id again or the
    ///   kept folder is gone.
    func restoreLine(_ removed: FlowRemovedLine, approvedByUser: Bool) async throws(FlowStoreError)

    /// Writes `set` into the `flow.json` of `flow`, adding it at the end when it is new; lines that
    /// name it and are elsewhere move into its folder.
    ///
    /// - Parameters:
    ///   - set: The set; its id stays when it is renamed, its name must not be empty.
    ///   - flow: The flow's slug.
    ///   - author: Who made the change, `nil` for the user. A line an agent's change makes work
    ///     waits for the user's Allow again, even if its text was allowed before.
    /// - Throws: `FlowStoreError`.
    func saveSet(_ set: FlowSet, in flow: String, changedBy author: FlowChange?) async throws(FlowStoreError)

    /// Removes set `id` from `flow`, with its lines or leaving them out of any set.
    ///
    /// The lines are written first, then `flow.json`. What a set holds is ``Flow/setOf(_:)``, so a
    /// role's "when the role finishes" lines go with it. Ungrouped lines move to the flow's root, and
    /// the set's folder is removed once nothing is left in it.
    ///
    /// - Parameters:
    ///   - id: The set.
    ///   - flow: The flow's slug.
    ///   - keepLines: `true` ungroups: the lines stay, out of any set, and the lines of a set that is
    ///     off are turned off so nothing starts working. `false` deletes the lines too, each into
    ///     its history.
    /// - Returns: What ``restoreSet(_:)`` brings back.
    /// - Throws: `FlowStoreError`; `noSuchLine` when the set is not in `flow.json`.
    @discardableResult
    func deleteSet(_ id: String, in flow: String, keepLines: Bool) async throws(FlowStoreError) -> FlowRemovedSet

    /// Puts a deleted set back at its place in `flow.json`, its lines that are still in the flow
    /// back in it, each with the switch it had; no Allow changes.
    ///
    /// - Throws: `FlowStoreError`; `changedSince` when the flow has a set with its id again.
    func restoreSet(_ removed: FlowRemovedSet) async throws(FlowStoreError)

    /// Writes `data` over the file `path` of the skill folder of `shown`, keeping the bytes it
    /// replaces in the file's history.
    ///
    /// The skill-file methods change only a skill folder that is there, never making it again, and
    /// approve as the user's save of the line does, but only the skill as shown: they allow what it
    /// runs once changed only when, just before the write, it ran what `shown` runs and did not wait
    /// for Allow; otherwise it waits, changed outside Drakkar.
    ///
    /// - Parameters:
    ///   - path: The file's path in the folder, such as `scripts/collect.sh`.
    ///   - data: Its new bytes.
    ///   - shown: The skill as the user saw it.
    ///   - flow: The flow's slug.
    ///   - approvedByUser: `false` for a version brought back from History: then the skill runs only
    ///     if that exact skill was allowed before.
    /// - Throws: `FlowStoreError`; `noSuchLine` when the skill folder is gone, `noSuchFile`.
    func saveSkillFile(_ path: String, data: Data, of shown: FlowLine, in flow: String, approvedByUser: Bool)
        async throws(FlowStoreError)

    /// Adds the file `path` with `data` to the skill folder of `shown`, not executable; approves as
    /// ``saveSkillFile(_:data:of:in:approvedByUser:)`` does for the user.
    ///
    /// - Throws: `FlowStoreError`; `invalidFilePath`, `fileTaken`, `noSuchLine`.
    func createSkillFile(_ path: String, data: Data, of shown: FlowLine, in flow: String) async throws(FlowStoreError)

    /// Renames the file `path` of the skill folder of `shown` to `newPath`, its history with it;
    /// approves as ``saveSkillFile(_:data:of:in:approvedByUser:)`` does for the user.
    ///
    /// - Throws: `FlowStoreError`; `invalidFilePath`, `fileTaken`, `noSuchFile`, `noSuchLine`.
    func renameSkillFile(_ path: String, to newPath: String, of shown: FlowLine, in flow: String)
        async throws(FlowStoreError)

    /// Moves the file `path` of the skill folder of `shown` to the Trash; approves as
    /// ``saveSkillFile(_:data:of:in:approvedByUser:)`` does for the user. Its history stays.
    ///
    /// - Returns: What ``restoreSkillFile(_:of:)`` brings back.
    /// - Throws: `FlowStoreError`; `writeFailed` when the Trash refuses it, and then nothing is deleted.
    func deleteSkillFile(_ path: String, of shown: FlowLine, in flow: String) async throws(FlowStoreError)
        -> FlowTrashedFile

    /// Moves a file ``deleteSkillFile(_:of:in:)`` put in the Trash back into the skill folder of
    /// `shown`; approves as ``saveSkillFile(_:data:of:in:approvedByUser:)`` does for the user, unless
    /// the file changed in the Trash.
    ///
    /// - Throws: `FlowStoreError`; `fileTaken`, `noSuchLine`; `changedSince` when the Trash no
    ///   longer holds it as a file.
    func restoreSkillFile(_ trashed: FlowTrashedFile, of shown: FlowLine) async throws(FlowStoreError)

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

    /// Copies `flow` with all its lines under a new name; skills are copied as folders, with their files.
    ///
    /// - Parameters:
    ///   - flow: The slug of the flow to copy.
    ///   - name: The copy's name.
    ///   - reserved: Slugs the copy must not take besides the flows' own, as for ``createFlow(named:avoiding:)``.
    /// - Returns: The copy's slug.
    /// - Throws: `FlowStoreError`.
    func duplicateFlow(_ flow: String, named name: String, avoiding reserved: Set<String>) async throws(FlowStoreError)
        -> String

    /// Removes `flow`; every line file, skill folder's `SKILL.md` and `flow.json` go to the history
    /// first, broken ones included.
    ///
    /// - Throws: `FlowStoreError`.
    func deleteFlow(_ flow: String) async throws(FlowStoreError)

    /// Earlier texts of line `id` in `flow`, newest first.
    func history(of id: String, in flow: String) async -> [FlowLineVersion]

    /// Earlier texts of the file `path` of skill `id` in `flow`, newest first; at most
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
    private static let log = Logger(subsystem: "dev.drakkar", category: "flows")
    private static let watchLatency = Duration.milliseconds(200)

    /// Name of the flows folder in the Application Support folder.
    package static let folderName = "flows"
    /// Name of the history folder in the Application Support folder.
    package static let historyFolderName = "flow-history"
    /// Versions kept per line.
    package static let historyLimit = 20

    private let folder: AppSupportFolder
    private let root: URL
    private let historyRoot: URL
    private let watcher: any FileWatcher
    private let now: @Sendable () -> Date
    /// `nil` refuses to delete a file of a skill folder: it goes only to the Trash.
    private let trash: FlowTrash?
    private var snapshot: FlowSnapshot?
    /// The flows as this store knows them, by slug: the last read plus its own changes since.
    ///
    /// A line that works on disk but not here started working without the store, so its Allow is
    /// withdrawn.
    private var known: [String: Flow] = [:]
    /// SHA-256 of what this store last wrote at each `<flow>/<file>`, `nil` once it removed the file.
    private var ownWrites: [String: String?] = [:]
    private var listeners: [UUID: AsyncStream<FlowSnapshot>.Continuation] = [:]
    private var watch: Task<Void, Never>?
    /// Read with the first snapshot.
    private var approvals: FlowApprovals?
    /// What `flow-activity.json` holds, as last written.
    private var activity: FlowActivity?
    /// The words no flow, line or set name may start with: those the agents reserve in their plugins.
    private let reservedNames: [String]
    /// What the agents run by themselves as they load a skill's text, which approvals ask Allow for.
    private let loading: any FlowLoadCommands

    /// Creates a store; nothing is read until the first `load()`.
    ///
    /// - Parameters:
    ///   - folder: Drakkar's Application Support folder; approvals are in its `flow-approvals.json`.
    ///   - watcher: Watches `flows/` for edits made outside Drakkar.
    ///   - now: The clock that names history files; replaced in tests.
    ///   - trash: Moves a deleted file of a skill folder to the Trash, ``systemTrash`` in the app; a
    ///     fake in tests; `nil` refuses to delete one.
    ///   - reservedNames: The words no flow, line or set name may start with.
    ///   - loading: What the agents run by themselves as they load a skill's text.
    package init(
        folder: AppSupportFolder,
        watcher: any FileWatcher,
        now: @escaping @Sendable () -> Date = Date.init,
        trash: FlowTrash? = nil,
        reservedNames: [String] = AgentAdapters.reservedFlowNames,
        loading: any FlowLoadCommands = AgentAdapters.flowLoadCommands
    ) {
        self.reservedNames = reservedNames
        self.loading = loading
        self.folder = folder
        root = folder.url.appending(path: Self.folderName, directoryHint: .isDirectory)
        historyRoot = folder.url.appending(path: Self.historyFolderName, directoryHint: .isDirectory)
        self.watcher = watcher
        self.now = now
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

    // MARK: - Reading

    package func load() -> FlowSnapshot {
        if let snapshot {
            return snapshot
        }
        createFirstFlowIfNeeded()
        var (flows, issues) = readFlows()
        if arrangeFolders(of: flows) {
            (flows, issues) = readFlows()
        }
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

    package func history(of id: String, in flow: String) -> [FlowLineVersion] {
        versions(in: historyFolder(flow: flow, line: id))
    }

    package func history(ofFile path: String, line id: String, in flow: String) -> [FlowLineVersion] {
        guard FlowSkillFolder.isSafe(path) else { return [] }
        return versions(in: fileHistoryFolder(flow: flow, line: id, path: path))
    }

    /// The versions in the history folder `folder` that read as text, newest first.
    private func versions(in folder: URL) -> [FlowLineVersion] {
        let authors = FlowVersionAuthors.read(in: folder)
        return historyFiles(in: folder).reversed().compactMap { file in
            guard let data = try? Data(contentsOf: file), let text = String(data: data, encoding: .utf8) else {
                return nil
            }
            let stamp = Self.stamp(of: file)
            return FlowLineVersion(
                stamp: stamp,
                text: text,
                changedBy: authors.versions[stamp].flatMap(FlowVersionAuthor.init(mark:))
            )
        }
    }

    /// Every flow on disk with the files that could not be read; a file that cannot be read keeps
    /// its version from the last snapshot.
    private func readFlows() -> (flows: [Flow], issues: [FlowIssue]) {
        let previous = snapshot
        var flows: [Flow] = []
        var issues: [FlowIssue] = []
        for folder in visibleItems(in: root) where isDirectory(folder) {
            let slug = folder.lastPathComponent
            guard FlowSlug.isValid(slug, reserved: reservedNames) else {
                issues.append(FlowIssue(file: slug, message: "the folder name is not kebab-case, like my-flow"))
                continue
            }
            flows.append(readFlow(slug, in: folder, previous: previous?.flow(slug), issues: &issues))
        }
        flows.sort { ($0.name.localizedLowercase, $0.slug) < ($1.name.localizedLowercase, $1.slug) }
        return (flows, issues)
    }

    /// Moves every line of `flows` that is not in the folder of its set there, once per launch: so a
    /// flow written before sets had folders gets them, and a set changed by hand while Drakkar was
    /// not running moves its line.
    ///
    /// Each line moves with one `rename`, and one that cannot stays where it is, which reads the
    /// same; a flow whose `flow.json` does not read is left as it is. Nothing a line runs depends on
    /// its folder, so no Allow changes.
    ///
    /// - Returns: Whether a line moved.
    private func arrangeFolders(of flows: [Flow]) -> Bool {
        var moved = false
        for flow in flows {
            guard let manifest = try? manifestForChange(flow) else { continue }
            arrange(flow.lines.map(\.id), in: flow.slug, as: flow, manifest: manifest) { moved = true }
        }
        return moved
    }

    /// The snapshot of `flows`, with the lines waiting for Allow as the approvals are now.
    private func makeSnapshot(flows: [Flow], issues: [FlowIssue]) -> FlowSnapshot {
        let approvals = loadedApprovals()
        var awaiting: Set<FlowLineRef> = []
        var changedBy: [FlowLineRef: String] = [:]
        for flow in flows {
            for line in flow.lines where !approvals.isApproved(line, inFlow: flow.slug, loading: loading) {
                let ref = FlowLineRef(flow: flow.slug, line: line.id)
                awaiting.insert(ref)
                changedBy[ref] = approvals.author(of: line, inFlow: flow.slug, loading: loading)
            }
        }
        return FlowSnapshot(flows: flows, issues: issues, awaitingApproval: awaiting, changedBy: changedBy)
    }

    private func loadedApprovals() -> FlowApprovals {
        if let approvals {
            return approvals
        }
        let read = FlowApprovals.read(folder: folder)
        approvals = read
        return read
    }

    private func readFlow(_ slug: String, in folder: URL, previous: Flow?, issues: inout [FlowIssue]) -> Flow {
        // Without a last good version a broken flow.json has no sets, so no line in one works.
        var manifest = previous?.manifest ?? FlowManifest(name: slug)
        do throws(FlowFileError) {
            var skipped: [FlowFileError] = []
            if let read = try readManifest(slug, skipped: &skipped) {
                manifest = read
            }
            issues += skipped.map { FlowIssue(file: "\(slug)/\($0.file)", message: $0.message, isSkippedFile: true) }
        } catch {
            issues.append(FlowIssue(file: "\(slug)/\(error.file)", message: error.message))
        }
        let layout = FlowLayout(folder: folder, sets: manifest.sets.map(\.id), reserved: reservedNames)
        issues += layout.problems.map {
            FlowIssue(file: "\(slug)/\($0.path)", message: $0.message, isSkippedFile: $0.isSkipped)
        }
        var lines: [FlowLine] = []
        var folders: [String: String] = [:]
        for item in layout.items {
            let path = "\(slug)/\(item.filePath)"
            let lastGood = previous?.line(item.id)
            if item.folder != nil {
                folders[item.id] = item.folder
            }
            if item.isSkillFolder {
                var skipped: [String] = []
                read(path: path, lastGood: lastGood, into: &lines, issues: &issues) { () throws(FlowFileError) in
                    let (line, left) = try readSkillFolder(item.url, id: item.id)
                    skipped = left
                    return line
                }
                // A symlink is not part of the skill; the user sees what was left out of it.
                issues += skipped.map { FlowIssue.skipped($0, inSkill: "\(slug)/\(item.path)") }
            } else {
                read(path: path, lastGood: lastGood, into: &lines, issues: &issues) { () throws(FlowFileError) in
                    try readLineFile(try readLine(item.url), id: item.id)
                }
            }
        }
        // Only where a line was read, or its last good version kept.
        let read = Set(lines.map(\.id))
        folders = folders.filter { id, _ in read.contains(id) }
        let flow = Flow(slug: slug, manifest: manifest, lines: lines, folders: folders)
        for line in flow.lines {
            guard let set = line.set, flow.set(set) == nil else { continue }
            issues.append(
                FlowIssue(
                    file: "\(slug)/\(flow.filePath(of: line))",
                    message: "set \"\(set)\" is not in flow.json, so the line does nothing",
                    isSkippedFile: true
                )
            )
        }
        return flow
    }

    /// Adds the line `reading` returns to `lines`; when it fails, reports `path` and keeps `lastGood`.
    private func read(
        path: String,
        lastGood: FlowLine?,
        into lines: inout [FlowLine],
        issues: inout [FlowIssue],
        _ reading: () throws(FlowFileError) -> FlowLine
    ) {
        do throws(FlowFileError) {
            lines.append(try reading())
        } catch {
            issues.append(FlowIssue(file: path, message: error.message))
            if let lastGood {
                lines.append(lastGood)
            }
        }
    }

    /// The skill in the folder `folder`: its `SKILL.md` and the files next to it, with the paths left
    /// out of it, such as `notes.md (a symlink)`.
    private func readSkillFolder(_ folder: URL, id: String) throws(FlowFileError) -> (FlowLine, [String]) {
        var line = try FlowFile.parseLine(try readLine(skillFile(in: folder)), id: id, reserved: reservedNames)
        guard case .skill(var skill) = line.kind else {
            throw FlowFileError(
                file: "\(id)/\(FlowFile.skillFileName)",
                problem: .notSkillInFolder(kind: FlowFile.kindName(of: line.kind))
            )
        }
        let contents = try FlowSkillFolder.read(folder)
        skill.files = contents.files
        skill.isFolder = true
        line.kind = .skill(skill)
        return (line, contents.skipped)
    }

    /// The flow's `flow.json` as it is on disk, `nil` when there is none; `skipped` gets the sets
    /// left out of it.
    private func readManifest(_ flow: String, skipped: inout [FlowFileError]) throws(FlowFileError) -> FlowManifest? {
        let file = manifestFile(flow)
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        } catch {
            throw FlowFileError(file: FlowFile.manifestName, problem: .unreadable(error.localizedDescription))
        }
        return try FlowFile.parseManifest(data, skipped: &skipped, reserved: reservedNames)
    }

    /// The manifest a change to `flow` starts from, read from disk just before the change.
    ///
    /// - Throws: `FlowStoreError.brokenManifest` when `flow.json` or a set in it does not read:
    ///   writing it from an older version, or without that set, would erase the user's edit.
    private func manifestForChange(_ flow: Flow) throws(FlowStoreError) -> FlowManifest {
        var skipped: [FlowFileError] = []
        let manifest: FlowManifest?
        do throws(FlowFileError) {
            manifest = try readManifest(flow.slug, skipped: &skipped)
        } catch {
            throw .brokenManifest(flow: flow.slug)
        }
        guard skipped.isEmpty else { throw .brokenManifest(flow: flow.slug) }
        return manifest ?? flow.manifest
    }

    private func readLine(_ file: URL) throws(FlowFileError) -> Data {
        do {
            return try Data(contentsOf: file)
        } catch {
            throw FlowFileError(file: file.lastPathComponent, problem: .unreadable(error.localizedDescription))
        }
    }

    // MARK: - Changes

    package func saveLine(
        _ line: FlowLine,
        in flow: String,
        approvedByUser: Bool,
        changedBy author: FlowChange?
    ) throws(FlowStoreError) {
        guard FlowSlug.isValid(line.id, reserved: reservedNames) else { throw .invalidLineID(line.id) }
        let current = try existingFlow(flow)
        var manifest = try manifestForChange(current)
        var after = known[flow] ?? current
        after.put(line)
        let place = try storage(of: line, in: flow, as: after, manifest: manifest)
        let stored = try asStored(line, at: place)
        let approval = FlowApprovals.key(for: stored, inFlow: flow, loading: loading)
        if approvedByUser {
            // The user allows what the page showed: a skill whose files changed on disk since keeps
            // waiting, as changed outside Drakkar.
            if let approval, approval == FlowApprovals.key(for: line, inFlow: flow, loading: loading) {
                try approve(approval)
            } else if let approval {
                try recordChange(approval, by: .outside)
            }
        } else if let author {
            if case .agent = author {
                let before = known[flow] ?? current
                var after = before
                after.put(stored)
                try withdrawAllow(of: after.needsAllowAgain(from: before), in: flow, by: author)
            }
            if let approval {
                try recordChange(approval, by: author)
            }
        }
        // Also when a write fails after the line moved: the snapshot shows where it is.
        defer { refresh() }
        try writeLine(line, at: place, stored: stored, in: flow, by: FlowVersionAuthor(writing: author))
        if !manifest.lines.contains(line.id) {
            manifest.lines.append(line.id)
            try writeManifest(manifest, flow: flow)
        }
        known[flow]?.put(stored)
        // The "when the role finishes" lines of a role are in its set, so they follow it.
        arrange(after.finishingLines(of: line.id), in: flow, as: after, manifest: manifest)
    }

    /// Withdraws the Allow of each line of `flow` in `lines` that runs something, noting `author` as
    /// who wrote it: a line that starts working without the user's own action waits for Allow
    /// again, even for a text allowed before.
    private func withdrawAllow(of lines: [FlowLine], in flow: String, by author: FlowChange) throws(FlowStoreError) {
        for line in lines {
            guard let approval = FlowApprovals.key(for: line, inFlow: flow, loading: loading) else { continue }
            try revoke(approval)
            try recordChange(approval, by: author)
        }
    }

    /// Writes the file of `line` at `place` for `author`, first moving it into the folder of its set,
    /// keeping the text it replaces in the history; a new skill folder also gets the files of `stored`.
    private func writeLine(
        _ line: FlowLine,
        at place: LinePlace,
        stored: FlowLine,
        in flow: String,
        by author: FlowVersionAuthor
    ) throws(FlowStoreError) {
        var item = place.target
        if let existing = place.existing {
            item = move(existing, to: place.target.folder, in: flow)
        }
        let text = Data(FlowFile.serialize(line).utf8)
        if let old = try? Data(contentsOf: item.file), old != text {
            try keepInHistory(old, flow: flow, entry: line.id)
        }
        if place.isNewFolder, case .skill(let skill) = stored.kind {
            try writeSkillFiles(skill.files, into: item, flow: flow, by: author)
        }
        try write(text, to: item.file, key: key(flow, item.filePath))
        noteAuthor(of: text, by: author, in: historyFolder(flow: flow, line: line.id))
    }

    /// Where the text of a line is written.
    private struct LinePlace {
        /// Where the line is now, `nil` for a new line.
        var existing: FlowLayout.Item?
        /// Where it belongs: in the folder of its set, as a file or skill folder like `existing`.
        var target: FlowLayout.Item

        /// A new skill, written as a folder.
        var isNewFolder: Bool { existing == nil && target.isSkillFolder }
    }

    /// Where `line` of `flow` is saved: in the folder of its set in `after` (the flow once saved),
    /// kept as it is now, a new skill as a folder, another new line as a file.
    ///
    /// - Throws: `FlowStoreError.writeFailed` for a line that is not a skill but has a skill folder,
    ///   or a new skill whose folder would be another folder.
    private func storage(of line: FlowLine, in flow: String, as after: Flow, manifest: FlowManifest)
        throws(FlowStoreError) -> LinePlace
    {
        let root = flowFolder(flow)
        let folder = targetFolder(of: line, in: flow, as: after, manifest: manifest)
        let isSkill =
            switch line.kind {
            case .skill: true
            default: false
            }
        if let existing = FlowLayout(folder: root, sets: manifest.sets.map(\.id), reserved: reservedNames).item(line.id)
        {
            guard isSkill || !existing.isSkillFolder else {
                throw .writeFailed(
                    path: existing.url.path(percentEncoded: false),
                    reason: "\(existing.path)/ is a skill folder, so only a skill can be saved there"
                )
            }
            let target = FlowLayout.Item(id: line.id, folder: folder, isSkillFolder: existing.isSkillFolder, in: root)
            return LinePlace(existing: existing, target: target)
        }
        let target = FlowLayout.Item(id: line.id, folder: folder, isSkillFolder: isSkill, in: root)
        // SKILL.md in the folder of a set named like the skill would hide the set's lines.
        if isSkill, folder == nil, manifest.sets.contains(where: { $0.id == line.id }),
            FileManager.default.fileExists(atPath: target.url.path(percentEncoded: false))
        {
            throw .writeFailed(
                path: target.url.path(percentEncoded: false),
                reason: "\(target.path)/ is the folder of a set; give the skill another name"
            )
        }
        return LinePlace(existing: nil, target: target)
    }

    /// The set folder `line` of `flow` belongs in once `after` is written, `nil` for the flow's root.
    ///
    /// A line is in the folder of its set (a "when the role finishes" line in its role's); a set that
    /// is not in `manifest`, or whose folder's name a skill folder or a file has, keeps it at the root.
    ///
    /// The name is compared exactly: on a case-insensitive disk a hand-made `Planning/` is where
    /// `planning/` would be, and reading skips it, so a line saved there would vanish. `names` are
    /// the names at the flow's root, listed once for many lines; `nil` lists them.
    private func targetFolder(
        of line: FlowLine,
        in flow: String,
        as after: Flow,
        manifest: FlowManifest,
        names listed: [String]? = nil
    ) -> String? {
        guard let set = after.setOf(line), manifest.sets.contains(where: { $0.id == set }) else { return nil }
        let root = flowFolder(flow)
        let names = listed ?? rootNames(of: flow)
        if names.contains(set) {
            let url = root.appending(path: set, directoryHint: .notDirectory)
            return FlowLayout.isFolder(url) && !FlowLayout.isSkillFolder(url) ? set : nil
        }
        return names.contains { $0.lowercased() == set.lowercased() } ? nil : set
    }

    /// Every name at the root of the folder of `flow`, hidden ones too.
    private func rootNames(of flow: String) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: FlowLayout.plainPath(flowFolder(flow)))) ?? []
    }

    /// Moves `item` of `flow` into `folder` and returns where it is; when it cannot move, it is
    /// written where it is, which reads the same.
    private func move(_ item: FlowLayout.Item, to folder: String?, in flow: String) -> FlowLayout.Item {
        guard item.folder != folder else { return item }
        let moved: FlowLayout.Item
        do throws(FlowLayout.MoveError) {
            moved = try FlowLayout.move(item, to: folder, in: flowFolder(flow))
        } catch {
            Self.log.notice("A line stays out of its set's folder: \(error.reason, privacy: .private)")
            return item
        }
        noteMove(from: item, to: moved, in: flow)
        return moved
    }

    /// Records the files of a moved line as this store's own writes, at their new paths, and their
    /// old paths as removed, so the watcher does not take the move for an edit.
    private func noteMove(from old: FlowLayout.Item, to new: FlowLayout.Item, in flow: String) {
        guard new.isSkillFolder else {
            ownWrites[key(flow, old.path)] = .some(nil)
            ownWrites[key(flow, new.path)] = (try? Data(contentsOf: new.url)).map(Self.hash)
            return
        }
        let files = [FlowFile.skillFileName] + ((try? FlowSkillFolder.read(new.url).files) ?? []).map(\.path)
        for file in files {
            ownWrites[key(flow, "\(old.path)/\(file)")] = .some(nil)
            let data = try? Data(contentsOf: new.url.appending(path: file, directoryHint: .notDirectory))
            ownWrites[key(flow, "\(new.path)/\(file)")] = data.map(Self.hash)
        }
    }

    /// Moves lines `ids` of `flow` into the folders of their sets in `after`, reading the flow's
    /// folder once; `moved` hears of each line that moved.
    private func arrange(
        _ ids: [String],
        in flow: String,
        as after: Flow,
        manifest: FlowManifest,
        moved: () -> Void = {}
    ) {
        guard !ids.isEmpty else { return }
        let layout = FlowLayout(folder: flowFolder(flow), sets: manifest.sets.map(\.id), reserved: reservedNames)
        let names = rootNames(of: flow)
        for id in ids {
            guard let line = after.line(id), let item = layout.item(id) else { continue }
            let folder = targetFolder(of: line, in: flow, as: after, manifest: manifest, names: names)
            if move(item, to: folder, in: flow) != item {
                moved()
            }
        }
    }

    /// `line` as it is once saved at `place`: a skill with the files its folder holds, which a save
    /// never rewrites; a new skill with the files it brings.
    ///
    /// - Throws: `FlowStoreError.writeFailed` when the folder cannot be read.
    private func asStored(_ line: FlowLine, at place: LinePlace) throws(FlowStoreError) -> FlowLine {
        guard case .skill(var skill) = line.kind else { return line }
        if !place.target.isSkillFolder {
            skill.files = []
            skill.isFolder = false
        } else if let existing = place.existing {
            do throws(FlowFileError) {
                skill.files = try FlowSkillFolder.read(existing.url).files
            } catch {
                throw .writeFailed(path: existing.url.path(percentEncoded: false), reason: error.message)
            }
            skill.isFolder = true
        } else {
            skill.files = skill.files.filter { FlowSkillFolder.isSafe($0.path) }
            skill.isFolder = true
        }
        var stored = line
        stored.kind = .skill(skill)
        return stored
    }

    /// Writes the files of a new skill folder `item` next to its `SKILL.md`, by `author`.
    private func writeSkillFiles(
        _ files: [FlowSkillFile],
        into item: FlowLayout.Item,
        flow: String,
        by author: FlowVersionAuthor
    ) throws(FlowStoreError) {
        do {
            try FlowSkillFolder.write(files, into: item.url)
        } catch {
            throw .writeFailed(path: item.url.path(percentEncoded: false), reason: error.localizedDescription)
        }
        for file in files where FlowSkillFolder.isSafe(file.path) {
            ownWrites[key(flow, "\(item.path)/\(file.path)")] = file.digest
            noteAuthor(of: file.data, by: author, in: fileHistoryFolder(flow: flow, line: item.id, path: file.path))
        }
    }

    package func approveLine(_ id: String, in flow: String, as shown: FlowLine) throws(FlowStoreError) {
        guard let line = try existingFlow(flow).line(id) else { throw .noSuchLine(flow: flow, line: id) }
        guard let approval = FlowApprovals.key(for: line, inFlow: flow, loading: loading) else { return }
        guard approval == FlowApprovals.key(for: shown, inFlow: flow, loading: loading) else {
            throw .changedSince(flow: flow, line: id)
        }
        try approve(approval)
        refresh()
    }

    private func approve(_ key: String) throws(FlowStoreError) {
        var updated = loadedApprovals()
        do {
            try updated.approve(key)
        } catch {
            throw .writeFailed(
                path: folder.file(FlowApprovals.fileName).path(percentEncoded: false),
                reason: "\(error)"
            )
        }
        approvals = updated
    }

    private func revoke(_ key: String) throws(FlowStoreError) {
        var updated = loadedApprovals()
        do {
            try updated.revoke(key)
        } catch {
            throw .writeFailed(
                path: folder.file(FlowApprovals.fileName).path(percentEncoded: false),
                reason: "\(error)"
            )
        }
        approvals = updated
    }

    private func recordChange(_ key: String, by author: FlowChange) throws(FlowStoreError) {
        var updated = loadedApprovals()
        do {
            try updated.recordChange(key, by: author.mark)
        } catch {
            throw .writeFailed(
                path: folder.file(FlowApprovals.fileName).path(percentEncoded: false),
                reason: "\(error)"
            )
        }
        approvals = updated
    }

    @discardableResult
    package func deleteLine(_ id: String, in flow: String) throws(FlowStoreError) -> FlowRemovedLine {
        var manifest = try manifestForChange(try existingFlow(flow))
        // Also when writing flow.json fails after the line went: the snapshot shows it gone.
        defer { refresh() }
        var removed = try removeLine(id, in: flow, manifest: manifest)
        removed.index = manifest.lines.firstIndex(of: id) ?? manifest.lines.count
        manifest.lines.removeAll { $0 == id }
        try writeManifest(manifest, flow: flow)
        known[flow]?.lines.removeAll { $0.id == id }
        return removed
    }

    /// Removes the file or skill folder of line `id`, wherever it is, keeping its text in the
    /// history; the set folder it leaves goes once empty.
    ///
    /// - Returns: The line as it was, its place in the order not yet set.
    /// - Throws: `FlowStoreError.writeFailed` for a skill folder inside a symlinked set folder:
    ///   moving it into the history would take it out of the link's target, the user's own folder.
    @discardableResult
    private func removeLine(_ id: String, in flow: String, manifest: FlowManifest) throws(FlowStoreError)
        -> FlowRemovedLine
    {
        let layout = FlowLayout(folder: flowFolder(flow), sets: manifest.sets.map(\.id), reserved: reservedNames)
        guard let item = layout.item(id), let old = try? Data(contentsOf: item.file) else {
            throw .noSuchLine(flow: flow, line: id)
        }
        try refuseInsideLink(item)
        // As it is on disk, so its Undo allows only what was there.
        let line: FlowLine?
        if item.isSkillFolder {
            line = try? readSkillFolder(item.url, id: id).0
        } else {
            line = try? readLineFile(old, id: id)
        }
        // A line whose file does not read is never allowed by its Undo.
        let waiting = line.map { !loadedApprovals().isApproved($0, inFlow: flow, loading: loading) } ?? true
        var removed = FlowRemovedLine(flow: flow, id: id, line: line, index: 0, wasWaiting: waiting)
        try keepInHistory(old, flow: flow, entry: id)
        if item.isSkillFolder {
            // A skill folder goes whole: its SKILL.md is a version in the history, the folder
            // itself is kept there too, scripts and all.
            removed.keptFolder = try keepFolderInHistory(item.url, flow: flow, entry: id)
            ownWrites[key(flow, item.filePath)] = .some(nil)
        } else {
            removed.text = old
            try remove(item.url, key: key(flow, item.filePath))
        }
        if item.folder != nil {
            FlowLayout.removeIfEmpty(item.url.deletingLastPathComponent())
        }
        return removed
    }

    /// The line in the line file `data`, a skill in it marked as kept in one file.
    private func readLineFile(_ data: Data, id: String) throws(FlowFileError) -> FlowLine {
        var line = try FlowFile.parseLine(data, id: id, reserved: reservedNames)
        if case .skill(var skill) = line.kind {
            skill.isFolder = false
            line.kind = .skill(skill)
        }
        return line
    }

    /// Refuses to remove `item` when it is a skill folder inside a symlinked set folder: moving it
    /// into the history would take it out of the link's target, the user's own folder.
    ///
    /// Only skill folders are refused: a line file there is deleted as the file, and its text stays
    /// in the history.
    private func refuseInsideLink(_ item: FlowLayout.Item) throws(FlowStoreError) {
        let parent = item.url.deletingLastPathComponent()
        guard item.isSkillFolder, item.folder != nil, FlowLayout.isSymlink(parent) else { return }
        throw .writeFailed(
            path: FlowLayout.plainPath(item.url),
            reason: "\(item.path)/ is inside a symlinked folder; delete it there"
        )
    }

    // MARK: - Undo

    package func restoreLine(_ removed: FlowRemovedLine, approvedByUser: Bool) throws(FlowStoreError) {
        let flow = removed.flow
        let id = removed.id
        let current = try existingFlow(flow)
        var manifest = try manifestForChange(current)
        let layout = FlowLayout(folder: flowFolder(flow), sets: manifest.sets.map(\.id), reserved: reservedNames)
        guard !manifest.lines.contains(id), layout.item(id) == nil, current.line(id) == nil else {
            throw .changedSince(flow: flow, line: id)
        }
        var after = known[flow] ?? current
        var folder: String?
        if let line = removed.line {
            after.put(line)
            folder = targetFolder(of: line, in: flow, as: after, manifest: manifest)
        }
        let isSkill = removed.keptFolder != nil
        var item = FlowLayout.Item(id: id, folder: folder, isSkillFolder: isSkill, in: flowFolder(flow))
        // As a move does, a skill folder never goes into a symlinked set folder, the user's own.
        if isSkill, folder != nil, FlowLayout.isSymlink(item.url.deletingLastPathComponent()) {
            item = FlowLayout.Item(id: id, folder: nil, isSkillFolder: true, in: flowFolder(flow))
        }
        let target = FlowLayout.plainPath(item.url)
        guard !FileManager.default.fileExists(atPath: target), !FlowLayout.isSymlink(item.url) else {
            throw .changedSince(flow: flow, line: id)
        }
        // Also when writing flow.json fails after the line came back: the snapshot shows it.
        defer { refresh() }
        let stored: FlowLine?
        if let kept = removed.keptFolder {
            try moveBack(historyFolder(flow: flow, line: id).appending(path: kept), to: item, in: flow)
            stored = try? readSkillFolder(item.url, id: id).0
        } else if let text = removed.text {
            try write(text, to: item.file, key: key(flow, item.filePath))
            stored = try? readLineFile(text, id: id)
        } else {
            throw .changedSince(flow: flow, line: id)
        }
        manifest.lines.insert(id, at: min(removed.index, manifest.lines.count))
        try writeManifest(manifest, flow: flow)
        guard let stored else { return }
        // What was deleted, not what came back: `refresh()` then withdraws Allow from a kept copy
        // switched on, or taken out of a set that is off, since it was deleted.
        if let line = removed.line { known[flow]?.put(line) }
        guard approvedByUser, let approval = FlowApprovals.key(for: stored, inFlow: flow, loading: loading) else {
            return
        }
        // A kept folder changed since it was deleted is not what the user saw.
        if let line = removed.line, approval == FlowApprovals.key(for: line, inFlow: flow, loading: loading) {
            try approve(approval)
        } else {
            try recordChange(approval, by: .outside)
        }
    }

    /// Moves the skill folder kept at `kept` back to `item` with one `rename` that never replaces
    /// anything, and records its files as this store's own writes.
    ///
    /// - Throws: `FlowStoreError.changedSince` when the kept folder is gone.
    private func moveBack(_ kept: URL, to item: FlowLayout.Item, in flow: String) throws(FlowStoreError) {
        let source = FlowLayout.plainPath(kept)
        guard FileManager.default.fileExists(atPath: source) || FlowLayout.isSymlink(kept) else {
            throw .changedSince(flow: flow, line: item.id)
        }
        let target = FlowLayout.plainPath(item.url)
        do {
            try FileManager.default.createDirectory(
                at: item.url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
        } catch {
            throw .writeFailed(path: target, reason: error.localizedDescription)
        }
        guard renamex_np(source, target, UInt32(RENAME_EXCL)) == 0 else {
            throw .writeFailed(path: target, reason: String(cString: strerror(errno)))
        }
        let files = [FlowFile.skillFileName] + ((try? FlowSkillFolder.read(item.url).files) ?? []).map(\.path)
        for file in files {
            let data = try? Data(contentsOf: item.url.appending(path: file, directoryHint: .notDirectory))
            ownWrites[key(flow, "\(item.path)/\(file)")] = data.map(Self.hash)
        }
    }

    package func restoreSet(_ removed: FlowRemovedSet) throws(FlowStoreError) {
        let flow = removed.flow
        let id = removed.set.id
        let current = try existingFlow(flow)
        var manifest = try manifestForChange(current)
        guard !manifest.sets.contains(where: { $0.id == id }) else { throw .changedSince(flow: flow, line: id) }
        manifest.sets.insert(removed.set, at: min(removed.index, manifest.sets.count))
        // Also when a line fails to move back: the snapshot shows where they are.
        defer { refresh() }
        try writeManifest(manifest, flow: flow)
        var after = known[flow] ?? current
        after.sets.insert(removed.set, at: min(removed.index, after.sets.count))
        known[flow]?.sets = after.sets
        // Only lines still out of any set: one the user put elsewhere since stays there.
        var lines: [FlowLine] = []
        for member in removed.members {
            guard var line = after.line(member.id), line.set == nil else { continue }
            line.set = member.set
            line.enabled = member.enabled
            after.put(line)
            lines.append(line)
        }
        for line in lines {
            let place = try storage(of: line, in: flow, as: after, manifest: manifest)
            let stored = try asStored(line, at: place)
            try writeLine(line, at: place, stored: stored, in: flow, by: .user)
            known[flow]?.put(stored)
        }
    }

    // MARK: - Skill files

    package func saveSkillFile(
        _ path: String,
        data: Data,
        of shown: FlowLine,
        in flow: String,
        approvedByUser: Bool
    ) throws(FlowStoreError) {
        let change = try skillChange(of: shown, in: flow)
        let index = try change.index(of: path, flow: flow)
        try checkFilePath(path, in: change.item)
        let old = change.skill.files[index]
        guard old.data != data else { return }
        try checkSize(of: change, adding: data.count - old.data.count)
        defer { refresh() }
        let history = fileHistoryFolder(flow: flow, line: shown.id, path: path)
        try keepVersion(old.data, in: history, fileExtension: nil)
        try write(data, to: change.url(of: path), key: key(flow, change.path(of: path)), makingFolders: false)
        noteAuthor(of: data, by: .user, in: history)
        var files = change.skill.files
        files[index] = FlowSkillFolder.file(path: path, data: data, executable: old.executable)
        try settle(change, files: files, approvedByUser: approvedByUser, in: flow)
    }

    package func createSkillFile(_ path: String, data: Data, of shown: FlowLine, in flow: String)
        throws(FlowStoreError)
    {
        let change = try skillChange(of: shown, in: flow)
        try checkFilePath(path, in: change.item)
        try checkFree(path, in: change)
        try checkSize(of: change, adding: data.count, files: 1)
        defer { refresh() }
        try makeFolders(to: path, in: change.item)
        try write(
            data,
            to: change.url(of: path),
            key: key(flow, change.path(of: path)),
            makingFolders: false,
            exclusive: true
        )
        noteAuthor(of: data, by: .user, in: fileHistoryFolder(flow: flow, line: shown.id, path: path))
        try settle(
            change,
            files: change.skill.files + [FlowSkillFolder.file(path: path, data: data)],
            approvedByUser: true,
            in: flow
        )
    }

    package func renameSkillFile(_ path: String, to newPath: String, of shown: FlowLine, in flow: String)
        throws(FlowStoreError)
    {
        let change = try skillChange(of: shown, in: flow)
        let index = try change.index(of: path, flow: flow)
        try checkFilePath(path, in: change.item)
        try checkFilePath(newPath, in: change.item)
        guard newPath != path else { return }
        try checkFree(newPath, in: change, except: path)
        defer { refresh() }
        try makeFolders(to: newPath, in: change.item)
        let source = FlowLayout.plainPath(change.url(of: path))
        let target = FlowLayout.plainPath(change.url(of: newPath))
        // Only a new case of the same name may land on it, as a case-insensitive disk sees it.
        let caseOnly = path.lowercased() == newPath.lowercased()
        guard (caseOnly ? rename(source, target) : renamex_np(source, target, UInt32(RENAME_EXCL))) == 0 else {
            throw .writeFailed(path: target, reason: String(cString: strerror(errno)))
        }
        var file = change.skill.files[index]
        ownWrites[key(flow, change.path(of: path))] = .some(nil)
        ownWrites[key(flow, change.path(of: newPath))] = file.digest
        moveFileHistory(of: shown.id, in: flow, from: path, to: newPath)
        file.path = newPath
        var files = change.skill.files
        files[index] = file
        try settle(change, files: files, approvedByUser: true, in: flow)
    }

    package func deleteSkillFile(_ path: String, of shown: FlowLine, in flow: String) throws(FlowStoreError)
        -> FlowTrashedFile
    {
        let change = try skillChange(of: shown, in: flow)
        let index = try change.index(of: path, flow: flow)
        try checkFilePath(path, in: change.item)
        let url = change.url(of: path)
        // Only into the Trash: without it, or when it refuses, nothing is deleted.
        guard let trash else {
            throw .writeFailed(path: FlowLayout.plainPath(url), reason: "the Trash is not available")
        }
        let trashed: URL
        do {
            trashed = try trash(url)
        } catch {
            throw .writeFailed(path: FlowLayout.plainPath(url), reason: error.localizedDescription)
        }
        defer { refresh() }
        ownWrites[key(flow, change.path(of: path))] = .some(nil)
        var files = change.skill.files
        let file = files.remove(at: index)
        try settle(change, files: files, approvedByUser: true, in: flow)
        return FlowTrashedFile(
            flow: flow,
            line: shown.id,
            path: path,
            trashed: trashed,
            digest: file.digest,
            executable: file.executable,
            wasWaiting: !change.approves
        )
    }

    package func restoreSkillFile(_ trashed: FlowTrashedFile, of shown: FlowLine) throws(FlowStoreError) {
        let flow = trashed.flow
        guard shown.id == trashed.line else { throw .noSuchLine(flow: flow, line: shown.id) }
        var change = try skillChange(of: shown, in: flow)
        try checkFilePath(trashed.path, in: change.item)
        try checkFree(trashed.path, in: change)
        // A symlink or folder put in its place in the Trash is not the file.
        let source = FlowLayout.plainPath(trashed.trashed)
        let attributes = try? FileManager.default.attributesOfItem(atPath: source)
        guard attributes?[.type] as? FileAttributeType == .typeRegular,
            let data = FileManager.default.contents(atPath: source)
        else { throw .changedSince(flow: flow, line: shown.id) }
        let executable = ((attributes?[.posixPermissions] as? Int) ?? 0) & 0o111 != 0
        try checkSize(of: change, adding: data.count, files: 1)
        defer { refresh() }
        try makeFolders(to: trashed.path, in: change.item)
        let target = FlowLayout.plainPath(change.url(of: trashed.path))
        guard renamex_np(source, target, UInt32(RENAME_EXCL)) == 0 else {
            throw .writeFailed(path: target, reason: String(cString: strerror(errno)))
        }
        let file = FlowSkillFolder.file(path: trashed.path, data: data, executable: executable)
        let unchanged = file.digest == trashed.digest && executable == trashed.executable
        change.approves = change.approves && unchanged && !trashed.wasWaiting
        ownWrites[key(flow, change.path(of: trashed.path))] = file.digest
        noteAuthor(
            of: data,
            by: unchanged ? .user : .outside,
            in: fileHistoryFolder(flow: flow, line: shown.id, path: trashed.path)
        )
        try settle(change, files: change.skill.files + [file], approvedByUser: true, in: flow)
    }

    /// A skill folder about to change, as it is on disk just before.
    private struct SkillChange {
        var item: FlowLayout.Item
        var before: FlowLine
        var skill: FlowSkill
        /// The change may allow what the skill runs once changed: just before it, the skill ran
        /// what the page showed and did not wait for Allow.
        var approves: Bool

        /// The file `path` of the folder.
        func url(of path: String) -> URL {
            item.url.appending(path: path, directoryHint: .notDirectory)
        }

        /// The path of the file `path` inside the flow's folder.
        func path(of path: String) -> String {
            "\(item.path)/\(path)"
        }

        /// Where the file `path` is among the skill's files.
        ///
        /// - Throws: `FlowStoreError.noSuchFile` when the folder has no such file.
        func index(of path: String, flow: String) throws(FlowStoreError) -> Int {
            guard let index = skill.files.firstIndex(where: { $0.path == path }) else {
                throw .noSuchFile(flow: flow, line: item.id, path: path)
            }
            return index
        }
    }

    /// The skill folder of `shown` as it is on disk now, and whether a change of the user's may allow it.
    ///
    /// - Throws: `FlowStoreError.noSuchLine` when `flow` has no skill folder with its id: a file is
    ///   never written into a skill folder made again.
    private func skillChange(of shown: FlowLine, in flow: String) throws(FlowStoreError) -> SkillChange {
        guard case .skill = shown.kind else { throw .noSuchLine(flow: flow, line: shown.id) }
        let manifest = try manifestForChange(try existingFlow(flow))
        guard
            let item = FlowLayout(folder: flowFolder(flow), sets: manifest.sets.map(\.id), reserved: reservedNames)
                .item(shown.id),
            item.isSkillFolder
        else { throw .noSuchLine(flow: flow, line: shown.id) }
        let before: FlowLine
        do throws(FlowFileError) {
            before = try readSkillFolder(item.url, id: shown.id).0
        } catch {
            throw .writeFailed(path: FlowLayout.plainPath(item.url), reason: error.message)
        }
        guard case .skill(let skill) = before.kind else { throw .noSuchLine(flow: flow, line: shown.id) }
        let approval = FlowApprovals.key(for: before, inFlow: flow, loading: loading)
        let waiting = approval.map { !loadedApprovals().keys.contains($0) } ?? false
        let approves = !waiting && approval == FlowApprovals.key(for: shown, inFlow: flow, loading: loading)
        return SkillChange(item: item, before: before, skill: skill, approves: approves)
    }

    /// Keeps the skill `change` left with `files` as this store's own; for a change of the user's
    /// allows what it runs when `change` may, and otherwise leaves it waiting, changed outside Drakkar.
    private func settle(_ change: SkillChange, files: [FlowSkillFile], approvedByUser: Bool, in flow: String)
        throws(FlowStoreError)
    {
        // From what the store knew, not from the disk just read: an edit of SKILL.md's header that
        // landed before the watcher saw it stays an outside change for `refresh()`.
        var after = known[flow]?.line(change.item.id) ?? change.before
        var skill: FlowSkill
        if case .skill(let known) = after.kind { skill = known } else { skill = change.skill }
        skill.files = files.sorted { $0.path < $1.path }
        after.kind = .skill(skill)
        known[flow]?.put(after)
        guard approvedByUser, let approval = FlowApprovals.key(for: after, inFlow: flow, loading: loading) else {
            return
        }
        if change.approves {
            try approve(approval)
        } else {
            try recordChange(approval, by: .outside)
        }
    }

    /// Refuses a path no file of the skill folder `item` may have: absolute, climbing out with `..`,
    /// hidden, `SKILL.md` in any case, or through a symlink.
    private func checkFilePath(_ path: String, in item: FlowLayout.Item) throws(FlowStoreError) {
        guard FlowSkillFolder.isSafe(path), path.lowercased() != FlowFile.skillFileName.lowercased(),
            !FlowSkillFolder.passesSymlink(path, in: item.url)
        else { throw .invalidFilePath(path) }
    }

    /// Refuses `path` when the folder of `change` has a file or folder there, in any case, or a file
    /// where a folder on its way would go; `old` is the file being renamed to it.
    private func checkFree(_ path: String, in change: SkillChange, except old: String? = nil) throws(FlowStoreError) {
        let lower = path.lowercased()
        let clash = change.skill.files.contains { file in
            let name = file.path.lowercased()
            return file.path != old && (name == lower || name.hasPrefix(lower + "/") || lower.hasPrefix(name + "/"))
        }
        var url = change.item.url
        var onDisk = false
        let parts = path.split(separator: "/").map(String.init)
        for (index, part) in parts.enumerated() {
            url = url.appending(path: part, directoryHint: .notDirectory)
            let isLast = index == parts.count - 1
            let exists = FileManager.default.fileExists(atPath: FlowLayout.plainPath(url)) || FlowLayout.isSymlink(url)
            if isLast ? exists && old?.lowercased() != lower : exists && !FlowLayout.isFolder(url) {
                onDisk = true
            }
        }
        guard !clash, !onDisk else { throw .fileTaken(path) }
    }

    /// Refuses a change that would take the folder of `change` over ``FlowSkillFolder`` limits, which
    /// reading it would then refuse.
    private func checkSize(of change: SkillChange, adding bytes: Int, files: Int = 0) throws(FlowStoreError) {
        let total = change.skill.files.reduce(0) { $0 + $1.data.count } + bytes
        guard change.skill.files.count + files <= FlowSkillFolder.fileLimit, total <= FlowSkillFolder.byteLimit else {
            throw .writeFailed(
                path: FlowLayout.plainPath(change.item.url),
                reason: "a skill folder holds at most \(FlowSkillFolder.fileLimit) files and "
                    + "\(FlowSkillFolder.byteLimit >> 20) MB besides \(FlowFile.skillFileName)"
            )
        }
    }

    /// Makes the folders on the way to `path` inside the skill folder `item`, never the skill folder
    /// itself.
    private func makeFolders(to path: String, in item: FlowLayout.Item) throws(FlowStoreError) {
        var url = item.url
        for part in path.split(separator: "/").dropLast() {
            url = url.appending(path: String(part), directoryHint: .isDirectory)
            guard !FlowLayout.isFolder(url) else { continue }
            do {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            } catch {
                throw .writeFailed(path: FlowLayout.plainPath(url), reason: error.localizedDescription)
            }
        }
    }

    /// Moves the history of the file `old` of skill `line` to `new`, unless `new` has one already.
    private func moveFileHistory(of line: String, in flow: String, from old: String, to new: String) {
        let source = fileHistoryFolder(flow: flow, line: line, path: old)
        let target = fileHistoryFolder(flow: flow, line: line, path: new)
        guard FlowLayout.isFolder(source), !FileManager.default.fileExists(atPath: FlowLayout.plainPath(target)) else {
            return
        }
        try? FileManager.default.moveItem(atPath: FlowLayout.plainPath(source), toPath: FlowLayout.plainPath(target))
    }

    // MARK: - Sets

    package func saveSet(_ set: FlowSet, in flow: String, changedBy author: FlowChange?) throws(FlowStoreError) {
        guard FlowSlug.isValid(set.id, reserved: reservedNames) else { throw .invalidLineID(set.id) }
        var stored = set
        stored.name = try validName(set.name)
        let current = try existingFlow(flow)
        var manifest = try manifestForChange(current)
        if let index = manifest.sets.firstIndex(where: { $0.id == set.id }) {
            // Only the user turns a set on; an agent's save built on a stale read keeps it off.
            if let author, case .agent = author, !manifest.sets[index].enabled { stored.enabled = false }
            manifest.sets[index] = stored
        } else {
            manifest.sets.append(stored)
        }
        if let author, case .agent = author {
            // Also a new set whose id lines already named: they start working.
            let before = known[flow] ?? current
            var after = before
            after.put(stored)
            try withdrawAllow(of: after.needsAllowAgain(from: before), in: flow, by: author)
        }
        try writeManifest(manifest, flow: flow)
        known[flow]?.put(stored)
        // Lines that named the set before flow.json had it go into its folder now.
        var after = known[flow] ?? current
        after.put(stored)
        arrange(after.lines.filter { after.setOf($0) == set.id }.map(\.id), in: flow, as: after, manifest: manifest)
        refresh()
    }

    @discardableResult
    package func deleteSet(_ id: String, in flow: String, keepLines: Bool) throws(FlowStoreError) -> FlowRemovedSet {
        let current = try existingFlow(flow)
        var manifest = try manifestForChange(current)
        guard let index = manifest.sets.firstIndex(where: { $0.id == id }) else {
            throw .noSuchLine(flow: flow, line: id)
        }
        let set = manifest.sets[index]
        let base = known[flow] ?? current
        let members = base.lines.filter { base.setOf($0) == id }
        // Off on disk or as last read: either way its lines did not work, and must not start.
        let wasOn = set.enabled && base.set(id)?.enabled == true
        let ungrouped = members.map { member in
            var line = member
            line.set = nil
            line.enabled = line.enabled && wasOn
            return line
        }
        var after = base
        after.sets.removeAll { $0.id == id }
        if keepLines {
            ungrouped.forEach { after.put($0) }
        } else {
            after.lines.removeAll { line in members.contains { $0.id == line.id } }
        }
        let removal = SetRemoval(id: id, members: Set(members.map(\.id)), keepLines: keepLines)
        let leftovers = try checkSetFolderCanEmpty(removal, in: flow, sets: manifest, after: after)
        // Also when a write fails after lines moved: the snapshot shows where they are.
        defer { refresh() }
        if keepLines {
            for line in ungrouped {
                let place = try storage(of: line, in: flow, as: after, manifest: manifest)
                let stored = try asStored(line, at: place)
                try writeLine(line, at: place, stored: stored, in: flow, by: .user)
                known[flow]?.put(stored)
            }
        } else {
            for member in members {
                do throws(FlowStoreError) {
                    try removeLine(member.id, in: flow, manifest: manifest)
                } catch {
                    // Already gone by hand: nothing left to remove.
                    guard case .noSuchLine = error else { throw error }
                }
            }
            let removed = Set(members.map(\.id))
            manifest.lines.removeAll(where: removed.contains)
            known[flow]?.lines.removeAll { removed.contains($0.id) }
        }
        // Lines of other sets or of none, and files that did not read, leave the folder too.
        for (item, target) in leftovers {
            _ = move(item, to: target, in: flow)
        }
        manifest.sets.removeAll { $0.id == id }
        try writeManifest(manifest, flow: flow)
        known[flow]?.sets.removeAll { $0.id == id }
        FlowLayout.removeIfEmpty(flowFolder(flow).appending(path: id, directoryHint: .isDirectory))
        let kept = keepLines ? members.map { FlowRemovedSet.Member(id: $0.id, set: $0.set, enabled: $0.enabled) } : []
        return FlowRemovedSet(flow: flow, set: set, index: index, members: kept)
    }

    /// A set being taken out of a flow.
    private struct SetRemoval {
        var id: String
        /// Ids of the set's lines.
        var members: Set<String>
        /// Ungroup rather than delete.
        var keepLines: Bool
    }

    /// Checks, before anything changes, that every line item in the folder of the set `removal`
    /// takes out can leave it: once the set is out of `flow.json` the folder is no set and nothing
    /// left in it is read.
    ///
    /// Lines of the set are deleted, or when they are kept move to where they belong in `after`;
    /// every other item moves to the folder its line belongs in, the root for a file that did not
    /// read. A skill folder of the set inside a symlinked set folder is refused as
    /// ``refuseInsideLink(_:)`` says.
    ///
    /// - Parameters:
    ///   - removal: The set and what happens to its lines.
    ///   - flow: The flow's slug.
    ///   - manifest: The manifest with the set, to find its folder.
    ///   - after: The flow once the set is gone.
    /// - Returns: The items that are not the set's, with the folder each moves to.
    /// - Throws: `FlowStoreError.writeFailed` naming the first item that cannot leave, such as
    ///   `planning/plan is a symlink; move it out first`.
    private func checkSetFolderCanEmpty(
        _ removal: SetRemoval,
        in flow: String,
        sets manifest: FlowManifest,
        after: Flow
    ) throws(FlowStoreError) -> [(FlowLayout.Item, String?)] {
        let root = flowFolder(flow)
        let names = rootNames(of: flow)
        var left = manifest
        left.sets.removeAll { $0.id == removal.id }
        var leftovers: [(FlowLayout.Item, String?)] = []
        for item in FlowLayout(folder: root, sets: manifest.sets.map(\.id), reserved: reservedNames).items
        where item.folder == removal.id {
            let isMember = removal.members.contains(item.id)
            if isMember, !removal.keepLines {
                try refuseInsideLink(item)
                continue
            }
            let target = after.line(item.id).flatMap {
                targetFolder(of: $0, in: flow, as: after, manifest: left, names: names)
            }
            if let problem = FlowLayout.moveProblem(item, to: target, in: root) {
                throw .writeFailed(path: FlowLayout.plainPath(item.url), reason: "\(problem); move it out first")
            }
            if !isMember {
                leftovers.append((item, target))
            }
        }
        return leftovers
    }

    package func createFlow(named name: String, avoiding reserved: Set<String>) throws(FlowStoreError) -> String {
        let name = try validName(name)
        let slug = FlowSlug.make(
            from: name,
            taken: takenSlugs().union(reserved),
            fallback: "flow",
            reserved: reservedNames
        )
        try writeManifest(FlowManifest(name: name), flow: slug)
        known[slug] = Flow(slug: slug, name: name)
        refresh()
        return slug
    }

    package func renameFlow(_ flow: String, to name: String) throws(FlowStoreError) {
        var manifest = try manifestForChange(try existingFlow(flow))
        manifest.name = try validName(name)
        try writeManifest(manifest, flow: flow)
        known[flow]?.name = manifest.name
        refresh()
    }

    package func duplicateFlow(_ flow: String, named name: String, avoiding reserved: Set<String>)
        throws(FlowStoreError) -> String
    {
        let source = try existingFlow(flow)
        let name = try validName(name)
        let slug = FlowSlug.make(
            from: name,
            taken: takenSlugs().union(reserved),
            fallback: "flow",
            reserved: reservedNames
        )
        let approvals = loadedApprovals()
        var manifest = source.manifest
        manifest.name = name
        // A skill named like a set takes that folder first, as in the source, so the set's lines
        // stay at the root rather than inside the skill.
        let namedLikeSet = source.lines.filter { line in
            guard case .skill = line.kind else { return false }
            return line.set == nil && source.set(line.id) != nil
        }
        for line in namedLikeSet + source.lines.filter({ !namedLikeSet.contains($0) }) {
            // Copying keeps the exact approved texts, so the copy runs only what the user allowed;
            // only the user can assign a flow to a project.
            if approvals.isApproved(line, inFlow: flow, loading: loading),
                let approval = FlowApprovals.key(for: line, inFlow: slug, loading: loading)
            {
                try approve(approval)
            }
            let text = Data(FlowFile.serialize(line).utf8)
            let folder = targetFolder(of: line, in: slug, as: source, manifest: manifest)
            if case .skill(let skill) = line.kind {
                // The copy is a new skill, so a folder, with the files the approval covers.
                let item = FlowLayout.Item(id: line.id, folder: folder, isSkillFolder: true, in: flowFolder(slug))
                try writeSkillFiles(skill.files, into: item, flow: slug, by: .user)
                try write(text, to: item.file, key: key(slug, item.filePath))
            } else {
                let item = FlowLayout.Item(id: line.id, folder: folder, isSkillFolder: false, in: flowFolder(slug))
                try write(text, to: item.file, key: key(slug, item.filePath))
            }
            noteAuthor(of: text, by: .user, in: historyFolder(flow: slug, line: line.id))
        }
        try writeManifest(manifest, flow: slug)
        // Skills of the copy are folders, as it reads them back.
        let copied = source.lines.map { line in
            guard case .skill(var skill) = line.kind else { return line }
            skill.isFolder = true
            var copy = line
            copy.kind = .skill(skill)
            return copy
        }
        known[slug] = Flow(slug: slug, manifest: manifest, lines: copied)
        refresh()
        return slug
    }

    package func deleteFlow(_ flow: String) throws(FlowStoreError) {
        _ = try existingFlow(flow)
        let folder = flowFolder(flow)
        if let manifest = try? Data(contentsOf: manifestFile(flow)) {
            try keepInHistory(manifest, flow: flow, entry: FlowFile.manifestName, fileExtension: "json")
        }
        // Every file that can be restored, also the ones that never parsed or are not in the order,
        // at the root and in every other folder: the sets' and those flow.json does not name.
        let others = visibleItems(in: folder).filter { FlowLayout.isFolder($0) && !FlowLayout.isSkillFolder($0) }
        // Also when a step fails part way: the snapshot shows what is left.
        defer { refresh() }
        for place in [folder] + others {
            try keepVersionsInHistory(in: place, flow: flow)
        }
        // The folder goes to the history whole, as it is: skill folders, folders inside a set's,
        // files that are no lines, and symlinks as links, their targets untouched. Deleting a flow
        // never loses a file of the user's.
        let history = historyRoot.appending(path: flow, directoryHint: .isDirectory)
        var date = now()
        var kept = history.appending(path: ".folder-\(Self.stamp(date))", directoryHint: .notDirectory)
        while FileManager.default.fileExists(atPath: FlowLayout.plainPath(kept)) || FlowLayout.isSymlink(kept) {
            date += 0.001
            kept = history.appending(path: ".folder-\(Self.stamp(date))", directoryHint: .notDirectory)
        }
        do {
            try FileManager.default.createDirectory(at: history, withIntermediateDirectories: true)
            try FileManager.default.moveItem(atPath: FlowLayout.plainPath(folder), toPath: FlowLayout.plainPath(kept))
        } catch {
            throw .writeFailed(path: folder.path(percentEncoded: false), reason: error.localizedDescription)
        }
        known[flow] = nil
    }

    /// Keeps the text of every line file of `folder` and the `SKILL.md` of every skill folder in it
    /// as a version in the history of `flow`, by id; nothing is moved.
    private func keepVersionsInHistory(in folder: URL, flow: String) throws(FlowStoreError) {
        for file in visibleItems(in: folder) where file.pathExtension == FlowFile.lineExtension {
            guard !FlowLayout.isFolder(file), let old = try? Data(contentsOf: file) else { continue }
            try keepInHistory(old, flow: flow, entry: file.deletingPathExtension().lastPathComponent)
        }
        for skill in visibleItems(in: folder) where FlowLayout.isSkillFolder(skill) {
            guard let old = try? Data(contentsOf: skillFile(in: skill)) else { continue }
            try keepInHistory(old, flow: flow, entry: skill.lastPathComponent)
        }
    }

    private func existingFlow(_ slug: String) throws(FlowStoreError) -> Flow {
        guard let flow = load().flow(slug) else { throw .noSuchFlow(slug) }
        return flow
    }

    private func validName(_ name: String) throws(FlowStoreError) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw .emptyName }
        return trimmed
    }

    /// Flow slugs in use, folders that did not load included.
    private func takenSlugs() -> Set<String> {
        Set(visibleItems(in: root).map(\.lastPathComponent)).union(load().flows.map(\.slug))
    }

    private func writeManifest(_ manifest: FlowManifest, flow: String) throws(FlowStoreError) {
        try write(FlowFile.serialize(manifest), to: manifestFile(flow), key: key(flow, FlowFile.manifestName))
    }

    /// Reads the folder again and tells listeners when something changed.
    ///
    /// Whatever differs from ``known`` came from outside this store, so a line it makes work waits
    /// for Allow; comparing on every read, not only on the watcher's, keeps an edit that lands
    /// next to the store's own write, in the same file or the same 200 ms, from slipping through.
    private func refresh() {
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

    private func createFirstFlowIfNeeded() {
        guard !visibleItems(in: root).contains(where: isDirectory) else { return }
        do {
            try writeManifest(FlowManifest(name: Flow.firstName), flow: Flow.firstSlug)
        } catch {
            Self.log.error(
                "Cannot create the first flow: \(ErrorKind.of(error), privacy: .public) \(error, privacy: .private)"
            )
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

    /// Marks each waiting skill or "when the task fits" rule an edit outside Drakkar changed.
    ///
    /// Without the mark the page says it waits because it runs something, as for a line written
    /// before Drakkar asked Allow for such lines; a waiting command is always "changed outside
    /// Drakkar" unless an agent wrote it, so it needs no mark.
    private func markOutsideEdits(to flows: [Flow]) {
        for flow in flows {
            for line in flow.lines where !line.runsByItself(loading: loading).isEmpty {
                let approvals = loadedApprovals()
                guard known[flow.slug]?.line(line.id) != line,
                    let approval = FlowApprovals.key(for: line, inFlow: flow.slug, loading: loading),
                    !approvals.keys.contains(approval), approvals.changedBy[approval] == nil
                else { continue }
                do {
                    try recordChange(approval, by: .outside)
                } catch {
                    Self.log.error("Noting an outside edit failed: \(String(describing: error), privacy: .private)")
                }
            }
        }
    }

    /// Keeps which lines of `flows` work in `flow-activity.json`, for the next launch to compare with.
    private func remember(_ flows: [Flow]) {
        let now = FlowActivity(flows: flows)
        guard now != activity else { return }
        do {
            try now.write(folder: folder)
            activity = now
        } catch {
            Self.log.error("Keeping the flow activity failed: \(String(describing: error), privacy: .private)")
        }
    }

    /// Withdraws the Allow of every line that runs something and that an edit outside Drakkar made
    /// work or armed (`working`: ``Flow/needsAllowAgain(from:)`` against what the store knew), as
    /// for an agent that turns one on through the flow tools: it then waits for Allow, `changed
    /// outside Drakkar`.
    ///
    /// Turning the line or its set on, taking it out of a set that is off, naming a set that
    /// `flow.json` gains, turning it on or moving it inside sets that are off, or doing any of that
    /// to the role of a "when the role finishes" line all count; so does a line or flow that was
    /// not there.
    private func withdrawAllowOfOutsideChanges(to flows: [Flow], working: (Flow) -> [FlowLine]) {
        for flow in flows {
            let approved = working(flow).filter { line in
                FlowApprovals.key(for: line, inFlow: flow.slug, loading: loading).map(loadedApprovals().keys.contains)
                    == true
            }
            do {
                try withdrawAllow(of: approved, in: flow.slug, by: .outside)
            } catch {
                Self.log.error("Withdrawing an Allow failed: \(String(describing: error), privacy: .private)")
            }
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
        // A file inside a skill folder is part of that line: `<flow>/<skill>/scripts/x.sh`.
        guard parts.count >= 2, !event.flags.contains(.isDirectory) else { return true }
        let path = parts.joined(separator: "/")
        guard let expected = ownWrites[path] else { return true }
        let data = try? Data(contentsOf: root.appending(path: path, directoryHint: .notDirectory))
        return data.map(Self.hash) != expected
    }

    /// Components of `path` below the flows folder; `nil` when it is not inside it.
    private func relativeParts(of path: String) -> [String]? {
        let plain = root.path(percentEncoded: false)
        // FSEvents reports real paths, such as /private/var for /var.
        let roots = [plain, root.resolvingSymlinksInPath().path(percentEncoded: false), "/private" + plain]
        for base in roots {
            let prefix = base.hasSuffix("/") ? base : base + "/"
            if path.hasPrefix(prefix) {
                return path.dropFirst(prefix.count).split(separator: "/").map(String.init)
            }
        }
        return nil
    }

    // MARK: - Files

    private func flowFolder(_ flow: String) -> URL {
        root.appending(path: flow, directoryHint: .isDirectory)
    }

    private func manifestFile(_ flow: String) -> URL {
        flowFolder(flow).appending(path: FlowFile.manifestName, directoryHint: .notDirectory)
    }

    private func skillFile(in folder: URL) -> URL {
        folder.appending(path: FlowFile.skillFileName, directoryHint: .notDirectory)
    }

    private func historyFolder(flow: String, line: String) -> URL {
        historyRoot.appending(path: flow, directoryHint: .isDirectory).appending(
            path: line,
            directoryHint: .isDirectory
        )
    }

    /// The history folder of the file `path` of skill `line`.
    ///
    /// It is `<line>/.versions/<path>` with `/` written `%2F`: hidden, so it is no version of
    /// `SKILL.md`, and not `.files-`, so removing kept skill folders never takes it.
    private func fileHistoryFolder(flow: String, line: String, path: String) -> URL {
        let name = path.replacingOccurrences(of: "%", with: "%25").replacingOccurrences(of: "/", with: "%2F")
        return historyFolder(flow: flow, line: line).appending(path: Self.fileVersionsName, directoryHint: .isDirectory)
            .appending(path: name, directoryHint: .isDirectory)
    }

    private static let fileVersionsName = ".versions"

    private func key(_ flow: String, _ file: String) -> String {
        "\(flow)/\(file)"
    }

    /// Writes `data` through a hidden temporary file renamed over the target, so a reader never
    /// sees half a file; a symlinked file is written at its target and keeps the target's permissions.
    ///
    /// - Parameters:
    ///   - data: The bytes.
    ///   - file: Where they go.
    ///   - key: The file's path inside `flows/`, for ``ownWrites``.
    ///   - makingFolders: `false` writes only into a folder that is there, so a skill folder removed
    ///     meanwhile is never made again.
    ///   - exclusive: `true` never replaces a file already there.
    /// - Throws: `FlowStoreError.writeFailed`.
    private func write(
        _ data: Data,
        to file: URL,
        key: String,
        makingFolders: Bool = true,
        exclusive: Bool = false
    ) throws(FlowStoreError) {
        let target = file.resolvingSymlinksInPath()
        let folder = target.deletingLastPathComponent()
        let temporary = folder.appending(
            path: ".\(target.lastPathComponent).\(UUID().uuidString).tmp",
            directoryHint: .notDirectory
        )
        do {
            if makingFolders {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            }
            try data.write(to: temporary)
            let path = target.path(percentEncoded: false)
            if let permissions = try? FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] {
                try FileManager.default.setAttributes(
                    [.posixPermissions: permissions],
                    ofItemAtPath: temporary.path(percentEncoded: false)
                )
            }
            let from = temporary.path(percentEncoded: false)
            let to = target.path(percentEncoded: false)
            let moved = exclusive ? renamex_np(from, to, UInt32(RENAME_EXCL)) : rename(from, to)
            guard moved == 0 else {
                throw CocoaError(
                    .fileWriteUnknown,
                    userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(errno))]
                )
            }
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw .writeFailed(path: target.path(percentEncoded: false), reason: error.localizedDescription)
        }
        ownWrites[key] = Self.hash(data)
    }

    private func remove(_ file: URL, key: String) throws(FlowStoreError) {
        do {
            try FileManager.default.removeItem(at: file)
        } catch {
            throw .writeFailed(path: file.path(percentEncoded: false), reason: error.localizedDescription)
        }
        ownWrites[key] = .some(nil)
    }

    /// Saves `text` as the newest version of `entry` (a line id, or `flow.json`) and drops versions
    /// beyond the limit.
    private func keepInHistory(
        _ text: Data,
        flow: String,
        entry: String,
        fileExtension: String = FlowFile.lineExtension
    ) throws(FlowStoreError) {
        try keepVersion(text, in: historyFolder(flow: flow, line: entry), fileExtension: fileExtension)
    }

    /// Saves `data` as the newest version in the history folder `folder`, `<stamp>.<fileExtension>`
    /// or a bare `<stamp>`, noting who wrote it, and drops versions beyond ``historyLimit``.
    private func keepVersion(_ data: Data, in folder: URL, fileExtension: String?) throws(FlowStoreError) {
        let name = { (date: Date) in fileExtension.map { "\(Self.stamp(date)).\($0)" } ?? Self.stamp(date) }
        var date = now()
        var file = folder.appending(path: name(date), directoryHint: .notDirectory)
        // Two saves in the same millisecond still keep both, in order.
        while FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) {
            date += 0.001
            file = folder.appending(path: name(date), directoryHint: .notDirectory)
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
        } catch {
            throw .writeFailed(path: file.path(percentEncoded: false), reason: error.localizedDescription)
        }
        var authors = FlowVersionAuthors.read(in: folder)
        let read = authors
        authors.versions[Self.stamp(of: file)] = authors.author(of: data)
        for old in historyFiles(in: folder).dropLast(Self.historyLimit) {
            try? FileManager.default.removeItem(at: old)
            authors.versions[Self.stamp(of: old)] = nil
        }
        if authors != read {
            authors.write(in: folder)
        }
    }

    /// Notes `author` as who wrote `data`, now on disk, for the version it becomes in the history
    /// folder `folder`.
    private func noteAuthor(of data: Data, by author: FlowVersionAuthor, in folder: URL) {
        var authors = FlowVersionAuthors.read(in: folder)
        let current = FlowVersionAuthors.Current(digest: FlowSkillFolder.digest(data), by: author.mark)
        guard authors.current != current else { return }
        authors.current = current
        authors.write(in: folder)
    }

    /// Moves a removed skill folder into the history of `entry`, as `.files-<stamp>`: hidden, so it
    /// is neither a version nor counted against the limit, but its scripts and other files stay.
    ///
    /// A symlinked folder moves as the link: the user's real folder stays where it is.
    ///
    /// - Returns: The kept folder's name.
    private func keepFolderInHistory(_ folder: URL, flow: String, entry: String) throws(FlowStoreError) -> String {
        let history = historyFolder(flow: flow, line: entry)
        var date = now()
        var kept = history.appending(path: ".files-\(Self.stamp(date))", directoryHint: .isDirectory)
        while FileManager.default.fileExists(atPath: kept.path(percentEncoded: false)) {
            date += 0.001
            kept = history.appending(path: ".files-\(Self.stamp(date))", directoryHint: .isDirectory)
        }
        do {
            try FileManager.default.createDirectory(at: history, withIntermediateDirectories: true)
            try FileManager.default.moveItem(atPath: FlowLayout.plainPath(folder), toPath: FlowLayout.plainPath(kept))
        } catch {
            throw .writeFailed(path: folder.path(percentEncoded: false), reason: error.localizedDescription)
        }
        let folders =
            ((try? FileManager.default.contentsOfDirectory(atPath: history.path(percentEncoded: false))) ?? [])
            .filter { $0.hasPrefix(".files-") }.sorted()
        for old in folders.dropLast(Self.keptFolderLimit) {
            // A kept symlink goes as the link, never its target.
            try? FileManager.default.removeItem(
                atPath: FlowLayout.plainPath(history.appending(path: old, directoryHint: .notDirectory))
            )
        }
        return kept.lastPathComponent
    }

    /// Removed skill folders kept per line; each holds every file of the skill, so fewer than versions.
    private static let keptFolderLimit = 5

    /// History files of one line or `flow.json`, oldest first.
    private func historyFiles(in folder: URL) -> [URL] {
        visibleItems(in: folder)
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func visibleItems(in folder: URL) -> [URL] {
        FlowLayout.visibleItems(in: folder)
    }

    private func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    private static func bySlug(_ flows: [Flow]) -> [String: Flow] {
        Dictionary(flows.map { ($0.slug, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// The stamp a version file is named by, without its extension.
    private static func stamp(of file: URL) -> String {
        file.deletingPathExtension().lastPathComponent
    }

    /// `yyyyMMdd-HHmmss-SSS` in UTC: sorts by time as text and has no `:` for Finder.
    private static func stamp(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second, .nanosecond], from: date)
        let millis = (parts.nanosecond ?? 0) / 1_000_000
        return String(
            format: "%04d%02d%02d-%02d%02d%02d-%03d",
            parts.year ?? 0,
            parts.month ?? 0,
            parts.day ?? 0,
            parts.hour ?? 0,
            parts.minute ?? 0,
            parts.second ?? 0,
            millis
        )
    }
}

extension FlowVersionAuthor {
    /// Who wrote a save `change` made: an import is the user's own pick, `nil` the user.
    fileprivate init(writing change: FlowChange?) {
        switch change {
        case .agent(let agent): self = .agent(agent)
        case .outside: self = .outside
        case .imported, nil: self = .user
        }
    }
}

extension Flow {
    /// Puts `line` in place of the line with its id, or at the end when there is none.
    fileprivate mutating func put(_ line: FlowLine) {
        if let index = lines.firstIndex(where: { $0.id == line.id }) {
            lines[index] = line
        } else {
            lines.append(line)
        }
    }

    /// The ids of the "when the role finishes" lines of role `id`.
    fileprivate func finishingLines(of id: String) -> [String] {
        lines.compactMap { line in
            guard case .roleDone(let done) = line.kind, done.role == id else { return nil }
            return line.id
        }
    }

    /// Puts `set` in place of the set with its id, or at the end when there is none.
    fileprivate mutating func put(_ set: FlowSet) {
        if let index = sets.firstIndex(where: { $0.id == set.id }) {
            sets[index] = set
        } else {
            sets.append(set)
        }
    }
}
