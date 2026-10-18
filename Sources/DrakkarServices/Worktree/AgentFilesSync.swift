import DrakkarCore
import Foundation
import Synchronization
import os

/// Where a copy's agent files go back to: its base's folder and the branch Drakkar compares it with.
package struct AgentFilesBase: Sendable, Hashable {
    /// The main checkout or the parent workspace.
    package var folder: URL
    /// Its branch, or the commit it is on when detached.
    package var ref: String

    package init(folder: URL, ref: String) {
        self.folder = folder
        self.ref = ref
    }
}

/// What one check of a copy found.
package enum AgentFilesCheck: Sendable, Hashable {
    /// The copy has no record: it was made with links, from a workspace without one, or by hand.
    case notSynced
    /// The copy's base is not the one it was made from (its parent went away): nothing goes by itself.
    /// The conflicts still open are given.
    case elsewhere([AgentFileConflict])
    /// No merge either way since the last check; the conflicts still open are given.
    case unchanged([AgentFileConflict])
    case carried(AgentFilesCarry)
    /// Git or the disk failed; the check said nothing about the files.
    case failed
}

/// Why a carry the user asked for did not run.
package enum AgentFilesError: Error, Sendable, Hashable {
    case notSynced
    /// The base asked for is not the one the copy was made from, at `base`.
    case elsewhere(base: String)
    /// More than ``AgentFileTree/fileLimit`` agent files.
    case tooManyFiles
    /// Another Drakkar held the repository's carry lock too long.
    case busy
    /// No such conflict is open.
    case noConflict
    case failed(String)
}

/// Carries the edits of a copy's agent files into its base when its branch is merged there, and the
/// base's into the copy when the base's branch is merged into the copy's.
package protocol AgentFilesSyncing: Sendable {
    /// The record of `copy`; `nil` when it is not synced.
    func record(of copy: URL) async -> AgentFilesRecord?

    /// Checks whether a merge either way happened since the last sync and carries the files when one did.
    ///
    /// - Parameters:
    ///   - copy: The workspace or agent copy.
    ///   - base: Where its files go back to.
    ///   - mergedTip: The copy's tip Drakkar saw merged into the base, such as by Review's Merge.
    /// - Returns: What the check found or carried.
    func check(_ copy: URL, base: AgentFilesBase, mergedTip: String?) async -> AgentFilesCheck

    /// Carries now, merged or not: for a squash or rebase Drakkar cannot tell from git.
    ///
    /// - Throws: `AgentFilesError`.
    func carry(_ direction: AgentFilesDirection, copy: URL, base: AgentFilesBase) async throws(AgentFilesError)
        -> AgentFilesCarry

    /// Settles one open conflict.
    ///
    /// - Throws: `AgentFilesError`.
    func resolve(_ conflict: AgentFileConflict, choice: AgentFileChoice, copy: URL, base: AgentFilesBase)
        async throws(AgentFilesError) -> AgentFilesCarry

    /// The copy's and the base's changes since the snapshot; `nil` when the copy is not synced.
    func summary(of copy: URL) async -> AgentFilesSummary?

    /// The snapshot's, the copy's and the base's version of one agent file of `copy`.
    func versions(of path: String, copy: URL) async -> AgentFileVersions?

    /// Saves what `copy` changed in its agent files since the snapshot, outside the project, before the
    /// copy is removed: edits not carried (unmerged, conflicted, squashed in a terminal) are never lost.
    ///
    /// - Parameters:
    ///   - copy: The copy about to go.
    ///   - repository: The project's name, the folder the saved edits go under.
    /// - Returns: Where they went and what they are; `nil` when nothing was left or saving is off.
    func keep(_ copy: URL, repository: String) async -> AgentFilesKept?
}

/// ``AgentFilesSyncing`` on the record and snapshot ``AgentFileCopies`` leaves in each copy's gitdir.
///
/// A copy's branch counts as merged into its base when the base's history holds its HEAD and that HEAD
/// has work of the copy's own since the last sync: a commit made there (its HEAD's reflog) or the HEAD a
/// check saw ahead, still in its history. A HEAD Drakkar saw merged (Review's Merge) counts when the base
/// holds it in history or as changes (a squash, as ``GitClient/holds(_:_:in:)`` says); a squash in a
/// terminal is left to Carry now.
/// The base counts as merged into the copy when their merge base moved past the last sync's. Each
/// file goes by a three-way merge from the snapshot (``AgentFileStep``); a conflicted one is not
/// written. Every carry of every copy runs one at a time, and across Drakkars under a lock in the
/// repository's common dir.
package struct AgentFilesSync: AgentFilesSyncing {
    private static let log = Logger(subsystem: "dev.drakkar", category: "worktree")
    /// HEAD reflog entries read for a commit made in the copy.
    static let reflogDepth = 200
    /// Commits made in the copy asked whether HEAD still has them, newest first.
    static let ownCommitLimit = 20
    /// Name of the lock file in the common dir.
    static let lockName = "drakkar-agent-files.lock"
    /// Tries, 100 ms apart, to take the lock another Drakkar holds: a removal waits for the check.
    static let lockTries = 20
    /// Folder of the agent-file edits saved from copies removed before they were carried, under the
    /// user's `~/.drakkar`.
    static let keptFolderName = "agent-files-kept"

    private let git: any GitClient
    /// Where ``keep(_:repository:)`` saves; `nil` saves nothing.
    private let keptRoot: URL?
    /// One carry or check at a time in this Drakkar (the same FIFO gate `git worktree add` uses).
    private let gate = WorktreeAddGate()
    private let memory = Memory()

    /// What earlier checks learnt, so a refresh that finds nothing new spawns no git process.
    private final class Memory: Sendable {
        /// What each copy's last check read of git's files without a process, and what it found, by path.
        let quiet = Mutex<[String: (quiet: Quiet, outcome: AgentFilesCheck)]>([:])
        /// The commits each copy's last check read, and what it found, by its path.
        let seen = Mutex<[String: (Seen, AgentFilesCheck)]>([:])
        /// Trial merges, by base commit and copy commit.
        let held = Mutex<[String: Bool]>([:])
        /// The edits last saved from each copy, by its path.
        let kept = Mutex<[String: [String]]>([:])
    }

    private struct Seen: Hashable {
        var head: String
        var baseTip: String
        var record: AgentFilesRecord
        var mergedTip: String?
    }

    /// - Parameters:
    ///   - git: Client for the git commands.
    ///   - keptRoot: Where edits of copies removed before they were carried are saved; `nil` saves none.
    package init(git: any GitClient, keptRoot: URL? = nil) {
        self.git = git
        self.keptRoot = keptRoot
    }

    /// The kept folder under `home`: `~/.drakkar/agent-files-kept`.
    package static func keptRoot(home: URL) -> URL {
        home.appending(path: ".drakkar/\(keptFolderName)", directoryHint: .isDirectory)
    }

    // MARK: - Reading

    package func record(of copy: URL) async -> AgentFilesRecord? {
        guard let store = try? await storeFolder(of: copy) else { return nil }
        return Self.readRecord(in: store)
    }

    package func summary(of copy: URL) async -> AgentFilesSummary? {
        await gate.run {
            guard let store = try? await storeFolder(of: copy), let record = Self.readRecord(in: store) else {
                return nil
            }
            let set = Self.fileSet(of: record)
            let base = URL(filePath: record.base, directoryHint: .isDirectory)
            let roots = record.roots
            guard let snapshot = try? AgentFileTree.scan(Self.snapshot(in: store), roots: roots, set: set),
                let copied = try? AgentFileTree.scan(copy, roots: roots, set: set),
                let based = try? AgentFileTree.scan(base, roots: roots, set: set)
            else { return nil }
            return AgentFilesSummary(
                base: base,
                roots: roots,
                copyChanges: AgentFileChange.changes(from: snapshot, to: copied),
                baseChanges: AgentFileChange.changes(from: snapshot, to: based),
                conflicts: record.conflicts
            )
        }
    }

    package func versions(of path: String, copy: URL) async -> AgentFileVersions? {
        guard let store = try? await storeFolder(of: copy), let record = Self.readRecord(in: store),
            Self.fileSet(of: record).carries(path)
        else { return nil }
        let base = URL(filePath: record.base, directoryHint: .isDirectory)
        return AgentFileVersions(
            snapshot: AgentFileTree.contents(of: path, in: Self.snapshot(in: store)),
            copy: AgentFileTree.contents(of: path, in: copy),
            base: AgentFileTree.contents(of: path, in: base)
        )
    }

    // MARK: - Keeping

    package func keep(_ copy: URL, repository: String) async -> AgentFilesKept? {
        guard let keptRoot else { return nil }
        return await gate.run { () async -> AgentFilesKept? in
            guard let store = try? await storeFolder(of: copy), let record = Self.readRecord(in: store) else {
                return nil
            }
            let set = Self.fileSet(of: record)
            let old = (try? AgentFileTree.scan(Self.snapshot(in: store), roots: record.roots, set: set)) ?? [:]
            let new: [String: AgentFileState]
            do {
                new = try AgentFileTree.scan(copy, roots: record.roots, set: set)
            } catch {
                Self.log.error(
                    "Agent files of a removed copy not saved: \(String(describing: error), privacy: .private)"
                )
                return nil
            }
            let changes = AgentFileChange.changes(from: old, to: new)
            guard !changes.isEmpty else { return nil }
            // A removal that stopped and runs again saves the same edits once.
            let key = Self.realPath(copy)
            let signature = changes.map { "\($0.path) \(new[$0.path]?.digest ?? "-")" }
            guard memory.kept.withLock({ $0[key] }) != signature else { return nil }
            memory.kept.withLock { kept in
                if kept.count >= 256 { kept.removeAll() }
                kept[key] = signature
            }
            let folder = Self.keptFolder(in: keptRoot, repository: repository, copy: copy)
            let staging = folder.appending(path: ".staging", directoryHint: .isDirectory)
            defer { try? FileManager.default.removeItem(at: staging) }
            for change in changes where change.kind != .deleted {
                do {
                    let content = try AgentFileTree.stage(
                        change.path,
                        from: copy,
                        expecting: new[change.path],
                        into: staging
                    )
                    try AgentFileTree.put(content, at: change.path, in: folder, expecting: .anything)
                } catch {
                    Self.log.error(
                        "An agent file of a removed copy not saved: \(String(describing: error), privacy: .private)"
                    )
                }
            }
            Self.writeManifest(of: changes, copy: copy, base: record.base, in: folder)
            Self.log.info(
                "Saved \(changes.count) agent files of a removed copy to \(folder.path(percentEncoded: false), privacy: .private)"
            )
            return AgentFilesKept(folder: folder, files: changes)
        }
    }

    /// `<root>/<repository>/<copy>-<time>`, with `-2`, `-3`… when that is taken.
    private static func keptFolder(in root: URL, repository: String, copy: URL) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let name = copy.lastPathComponent + "-" + formatter.string(from: Date())
        let parent = root.appending(path: safeName(repository), directoryHint: .isDirectory)
        var folder = parent.appending(path: name, directoryHint: .isDirectory)
        var number = 2
        while FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)) {
            folder = parent.appending(path: "\(name)-\(number)", directoryHint: .isDirectory)
            number += 1
        }
        return folder
    }

    private static func safeName(_ name: String) -> String {
        let safe = name.map { $0 == "/" || $0 == ":" ? "-" : $0 }
        return safe.isEmpty || name == "." || name == ".." ? "project" : String(safe)
    }

    /// `kept.json` beside the saved files: which copy, its base, and every change, deletions included.
    private static func writeManifest(of changes: [AgentFileChange], copy: URL, base: String, in folder: URL) {
        let files = changes.map { change -> [String: String] in
            let kind =
                switch change.kind {
                case .added: "added"
                case .modified: "modified"
                case .deleted: "deleted"
                }
            return ["path": change.path, "change": kind]
        }
        let manifest: [String: Any] = [
            "copy": copy.path(percentEncoded: false), "base": base,
            "saved": ISO8601DateFormatter().string(from: Date()), "files": files,
        ]
        do {
            try AgentFileTree.makeFolder(folder)
            let data = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: folder.appending(path: "kept.json", directoryHint: .notDirectory))
        } catch {
            log.error("The list of saved agent files not written: \(String(describing: error), privacy: .private)")
        }
    }

    // MARK: - Checking

    package func check(_ copy: URL, base: AgentFilesBase, mergedTip: String?) async -> AgentFilesCheck {
        await gate.run { await checkInGate(copy, base: base, mergedTip: mergedTip) }
    }

    private func checkInGate(_ copy: URL, base: AgentFilesBase, mergedTip: String?) async -> AgentFilesCheck {
        guard let store = try? await storeFolder(of: copy), let record = Self.readRecord(in: store) else {
            return .notSynced
        }
        guard Self.samePlace(record.base, base.folder) else { return .elsewhere(record.conflicts) }
        let key = Self.realPath(copy)
        // Git's own files first, read without a process: a refresh where nothing moved spawns none.
        let signal = Self.linkedGitdir(of: copy).flatMap { Self.signal(gitdir: $0, baseRef: base.ref) }
        let quiet = signal.map { Quiet(signal: $0, record: record, mergedTip: mergedTip) }
        if let quiet, let known = memory.quiet.withLock({ $0[key] }), known.quiet == quiet {
            return known.outcome
        }
        let outcome = await readAndCarry(copy, base: base, mergedTip: mergedTip, store: store, record: record)
        if let signal {
            // The record as the check left it, so its own write does not count as a move.
            let after = Self.readRecord(in: store) ?? record
            let settled: AgentFilesCheck = outcome == .failed ? .failed : .unchanged(after.conflicts)
            memory.quiet.withLock { known in
                if known.count >= 1024 { known.removeAll() }
                known[key] = (Quiet(signal: signal, record: after, mergedTip: mergedTip), settled)
            }
        }
        return outcome
    }

    /// Reads the copy's and the base's commits and carries the files when a merge happened either way.
    ///
    /// A failure is kept with the commits it read: it is not tried again until one of them moves.
    private func readAndCarry(
        _ copy: URL,
        base: AgentFilesBase,
        mergedTip: String?,
        store: URL,
        record: AgentFilesRecord
    ) async -> AgentFilesCheck {
        let read = try? await gitCall { () async throws -> (String?, String?) in
            (try await git.revision("HEAD", in: copy), try await git.revision(base.ref, in: base.folder))
        }
        guard let head = read?.0, let baseTip = read?.1 else { return .failed }
        let key = Self.realPath(copy)
        let seen = Seen(head: head, baseTip: baseTip, record: record, mergedTip: mergedTip)
        if let known = memory.seen.withLock({ $0[key] }), known.0 == seen { return known.1 }
        var record = record
        let outcome: AgentFilesCheck
        do {
            let before = record
            let moment = Moment(copy: copy, base: base, store: store, head: head, baseTip: baseTip)
            var carry = try await carryIfMerged(moment, mergedTip: mergedTip, record: &record)
            if carry == nil { carry = try await bringIfTaken(moment, record: &record) }
            if record != before { try Self.writeRecord(record, in: store) }
            outcome = carry.map(AgentFilesCheck.carried) ?? .unchanged(record.conflicts)
        } catch {
            Self.log.error("Syncing agent files failed: \(String(describing: error), privacy: .private)")
            memory.seen.withLock { $0[key] = (seen, .failed) }
            return .failed
        }
        let after = Seen(head: head, baseTip: baseTip, record: record, mergedTip: mergedTip)
        memory.seen.withLock { $0[key] = (after, .unchanged(record.conflicts)) }
        return outcome
    }

    /// What a check read without a process, and the record and tip it was asked with.
    private struct Quiet: Hashable {
        var signal: [String]
        var record: AgentFilesRecord
        var mergedTip: String?
    }

    /// Stamps of the files git rewrites when the copy's HEAD or the base's branch moves: the copy's
    /// `HEAD` (with what it says) and the ref it names, the base's ref and `packed-refs`; `nil` when the
    /// layout is not the usual one, so the check asks git.
    static func signal(gitdir: URL, baseRef: String) -> [String]? {
        guard let common = commonDir(of: gitdir) else { return nil }
        let headFile = gitdir.appending(path: "HEAD", directoryHint: .notDirectory)
        guard
            let head = FileManager.default.contents(atPath: headFile.path(percentEncoded: false))
                .flatMap({ String(data: $0, encoding: .utf8) })?.trimmingCharacters(in: .whitespacesAndNewlines)
        else { return nil }
        var files = [headFile, common.appending(path: "packed-refs", directoryHint: .notDirectory)]
        if head.hasPrefix("ref: ") { files.append(common.appending(path: String(head.dropFirst(5)))) }
        let isCommit = baseRef.count >= 40 && baseRef.allSatisfy(\.isHexDigit)
        if !isCommit {
            // HEAD of a detached base, or a name git resolves otherwise: only git can say.
            guard baseRef != "HEAD", !baseRef.hasPrefix("refs/") else { return nil }
            files.append(common.appending(path: "refs/heads/" + baseRef))
        }
        return [head] + files.map(stamp)
    }

    /// The common dir a linked worktree's gitdir names in its `commondir` file.
    private static func commonDir(of gitdir: URL) -> URL? {
        let file = gitdir.appending(path: "commondir", directoryHint: .notDirectory)
        guard
            let text = FileManager.default.contents(atPath: file.path(percentEncoded: false))
                .flatMap({ String(data: $0, encoding: .utf8) })?.trimmingCharacters(in: .whitespacesAndNewlines),
            !text.isEmpty
        else { return nil }
        let common =
            text.hasPrefix("/") ? URL(filePath: text, directoryHint: .isDirectory) : gitdir.appending(path: text)
        return common.standardizedFileURL
    }

    /// The file's identity and time of change, or that it is absent.
    private static func stamp(_ file: URL) -> String {
        let path = file.path(percentEncoded: false)
        var info = stat()
        guard lstat(path, &info) == 0 else { return path + " absent" }
        return "\(path) \(info.st_ino) \(info.st_size) \(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec)"
    }

    /// One check's copy, base and the commits it read.
    private struct Moment {
        let copy: URL
        let base: AgentFilesBase
        let store: URL
        let head: String
        let baseTip: String
    }

    /// Carries the copy's files into the base when the base took its own work since the last sync.
    private func carryIfMerged(_ moment: Moment, mergedTip: String?, record: inout AgentFilesRecord)
        async throws(AgentFilesError) -> AgentFilesCarry?
    {
        let (copy, head, baseTip) = (moment.copy, moment.head, moment.baseTip)
        guard head != record.copyTip else { return nil }
        let hold = try await hold(baseTip, head, in: copy)
        // Changes only are no proof of a merge (a cherry-pick from the base, a commit and its revert):
        // they count only for the tip Drakkar saw merged, such as Review's squash.
        let mergedByDrakkar = head == mergedTip && hold != .lacks
        guard mergedByDrakkar || hold == .inHistory else {
            if hold == .lacks { record.aheadTip = head }
            return nil
        }
        var carry: AgentFilesCarry?
        var own = mergedByDrakkar
        if !own { own = try await hasOwnWork(copy, head: head, record: record) }
        if own {
            carry = try await carryLocked(
                .toBase,
                copy: copy,
                base: moment.base.folder,
                record: &record,
                store: moment.store
            )
            let fork = try await gitCall { try await git.mergeBase(head, baseTip, in: copy) }
            record.baseTip = fork ?? record.baseTip
        }
        // Carried, or nothing of its own reached the base: a fast-forward to its commits, or work reset away.
        record.copyTip = head
        record.aheadTip = nil
        return carry
    }

    /// Carries the base's files into the copy when the copy took newer base commits in.
    private func bringIfTaken(_ moment: Moment, record: inout AgentFilesRecord) async throws(AgentFilesError)
        -> AgentFilesCarry?
    {
        let copy = moment.copy
        guard let fork = try await gitCall({ try await git.mergeBase(moment.head, moment.baseTip, in: copy) }),
            fork != record.baseTip
        else { return nil }
        var carry: AgentFilesCarry?
        if try await isNewer(fork, than: record.baseTip, in: copy) {
            carry = try await carryLocked(
                .fromBase,
                copy: copy,
                base: moment.base.folder,
                record: &record,
                store: moment.store
            )
        }
        record.baseTip = fork
        return carry
    }

    /// True when `head`, which the base's history holds, has work made in the copy since the last sync.
    ///
    /// The base then took that work by a merge. A commit the copy reset away does not count.
    private func hasOwnWork(_ copy: URL, head: String, record: AgentFilesRecord) async throws(AgentFilesError)
        -> Bool
    {
        let made = try await gitCall {
            AgentFilesSyncRule.commitsMade(
                try await git.headReflog(depth: Self.reflogDepth, in: copy),
                since: record.copyTip
            )
        }
        for commit in ([record.aheadTip].compactMap(\.self) + made).prefix(Self.ownCommitLimit) {
            if commit == head { return true }
            // In HEAD's history, so the base that holds HEAD holds it too. One git gc took is not.
            if (try? await git.commitCount("\(head)..\(commit)", in: copy)) == 0 { return true }
        }
        return false
    }

    /// How the commit `baseTip` holds `head`.
    private enum Hold {
        case inHistory
        /// Not in its history, but merging it would change no file.
        case changes
        case lacks
    }

    private func hold(_ baseTip: String, _ head: String, in copy: URL) async throws(AgentFilesError) -> Hold {
        let missing = try await gitCall { try await git.commitCount("\(baseTip)..\(head)", in: copy) }
        guard missing > 0 else { return .inHistory }
        let key = baseTip + ".." + head
        if let known = memory.held.withLock({ $0[key] }) { return known ? .changes : .lacks }
        let held = try await gitCall { try await git.holdsChanges(baseTip, of: head, in: copy) }
        memory.held.withLock { known in
            if known.count >= 256 { known.removeAll() }
            known[key] = held
        }
        return held ? .changes : .lacks
    }

    /// True when `fork` comes after `last` in history; any fork is newer than none.
    private func isNewer(_ fork: String, than last: String?, in copy: URL) async throws(AgentFilesError) -> Bool {
        guard let last else { return true }
        return try await gitCall { try await git.commitCount("\(fork)..\(last)", in: copy) } == 0
    }

    // MARK: - Carrying on request

    package func carry(_ direction: AgentFilesDirection, copy: URL, base: AgentFilesBase) async throws(AgentFilesError)
        -> AgentFilesCarry
    {
        try await gate.run { () async throws(AgentFilesError) -> AgentFilesCarry in
            let store = try await storeFolder(of: copy)
            guard var record = Self.readRecord(in: store) else { throw .notSynced }
            guard Self.samePlace(record.base, base.folder) else { throw .elsewhere(base: record.base) }
            let carry = try await carryLocked(direction, copy: copy, base: base.folder, record: &record, store: store)
            try Self.writeRecord(record, in: store)
            return carry
        }
    }

    package func resolve(_ conflict: AgentFileConflict, choice: AgentFileChoice, copy: URL, base: AgentFilesBase)
        async throws(AgentFilesError) -> AgentFilesCarry
    {
        try await gate.run { () async throws(AgentFilesError) -> AgentFilesCarry in
            let store = try await storeFolder(of: copy)
            guard var record = Self.readRecord(in: store) else { throw .notSynced }
            guard Self.samePlace(record.base, base.folder) else { throw .elsewhere(base: record.base) }
            guard record.conflicts.contains(conflict) else { throw .noConflict }
            let carry = try await withLock(of: copy) { () async throws(AgentFilesError) -> AgentFilesCarry in
                var pass = Pass(
                    direction: conflict.direction,
                    copy: copy,
                    base: base.folder,
                    store: store,
                    set: Self.fileSet(of: record)
                )
                await pass.settle(conflict.path, choice: choice, git: git)
                return pass.finish(into: &record)
            }
            try Self.writeRecord(record, in: store)
            return carry
        }
    }

    // MARK: - The carry

    private func carryLocked(
        _ direction: AgentFilesDirection,
        copy: URL,
        base: URL,
        record: inout AgentFilesRecord,
        store: URL
    ) async throws(AgentFilesError) -> AgentFilesCarry {
        let set = Self.fileSet(of: record)
        let roots = record.roots
        var current = record
        let carry = try await withLock(of: copy) { () async throws(AgentFilesError) -> AgentFilesCarry in
            var pass = Pass(direction: direction, copy: copy, base: base, store: store, set: set)
            try await pass.run(roots: roots, git: git)
            return pass.finish(into: &current)
        }
        record = current
        if !carry.isEmpty {
            let changed = carry.carried.count
            let open = carry.conflicts.count
            Self.log.info(
                "Carried \(changed) agent files \(direction.rawValue, privacy: .public), \(open) conflicts"
            )
        }
        return carry
    }

    /// Runs `body` under the repository's carry lock, which another Drakkar on the same repository takes too.
    private func withLock<T: Sendable>(
        of copy: URL,
        _ body: () async throws(AgentFilesError) -> T
    ) async throws(AgentFilesError) -> T {
        let common = try await gitCall { try await git.commonDir(in: copy) }
        let path = common.appending(path: Self.lockName, directoryHint: .notDirectory).path(percentEncoded: false)
        let descriptor = open(path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw .failed("cannot open \(path): \(String(cString: strerror(errno)))") }
        defer { close(descriptor) }
        var tries = 0
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            tries += 1
            guard errno == EWOULDBLOCK, tries < Self.lockTries else { throw .busy }
            try? await Task.sleep(for: .milliseconds(100))
        }
        defer { flock(descriptor, LOCK_UN) }
        return try await body()
    }

    // MARK: - Helpers

    private func storeFolder(of copy: URL) async throws(AgentFilesError) -> URL {
        if let gitdir = Self.linkedGitdir(of: copy) {
            return gitdir.appending(path: AgentFilesRecord.folderName, directoryHint: .isDirectory)
        }
        return try await gitCall { try await git.gitPath(AgentFilesRecord.folderName, in: copy) }
    }

    /// The gitdir a linked worktree's `.git` file names (`gitdir: <path>`), read on every call: a new
    /// worktree at the path of a removed one gets another gitdir. `nil` for anything else, such as the
    /// main checkout's `.git` folder.
    static func linkedGitdir(of copy: URL) -> URL? {
        let file = copy.appending(path: ".git", directoryHint: .notDirectory).path(percentEncoded: false)
        var info = stat()
        guard lstat(file, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size < 4096,
            let text = FileManager.default.contents(atPath: file).flatMap({ String(data: $0, encoding: .utf8) }),
            let line = text.split(whereSeparator: \.isNewline).first, line.hasPrefix("gitdir: ")
        else { return nil }
        let path = String(line.dropFirst("gitdir: ".count))
        let gitdir = path.hasPrefix("/") ? URL(filePath: path, directoryHint: .isDirectory) : copy.appending(path: path)
        return gitdir.standardizedFileURL
    }

    private func gitCall<T>(_ body: () async throws -> T) async throws(AgentFilesError) -> T {
        do {
            return try await body()
        } catch {
            throw .failed(String(describing: error))
        }
    }

    static func snapshot(in store: URL) -> URL {
        store.appending(path: AgentFilesRecord.snapshotFolder, directoryHint: .isDirectory)
    }

    static func readRecord(in store: URL) -> AgentFilesRecord? {
        let file = store.appending(path: AgentFilesRecord.fileName, directoryHint: .notDirectory)
        guard let data = FileManager.default.contents(atPath: file.path(percentEncoded: false)) else { return nil }
        return AgentFilesRecord.decode(data)
    }

    static func writeRecord(_ record: AgentFilesRecord, in store: URL) throws(AgentFilesError) {
        let file = store.appending(path: AgentFilesRecord.fileName, directoryHint: .notDirectory)
        do {
            try record.encoded().write(to: file, options: .atomic)
        } catch {
            throw .failed(error.localizedDescription)
        }
    }

    static func fileSet(of record: AgentFilesRecord) -> AgentFileSet {
        AgentFileSet.all.first { $0.agent == record.agent } ?? .claude
    }

    /// True when `recorded` and `folder` are one folder, links resolved.
    static func samePlace(_ recorded: String, _ folder: URL) -> Bool {
        realPath(URL(filePath: recorded, directoryHint: .isDirectory)) == realPath(folder)
    }

    /// The path of `url` with every link resolved and no trailing `/`; as given when it does not exist.
    static func realPath(_ url: URL) -> String {
        let given = url.standardizedFileURL.path(percentEncoded: false)
        let resolved =
            realpath(given, nil).map { pointer in
                defer { free(pointer) }
                return String(cString: pointer)
            } ?? given
        return resolved.count > 1 && resolved.hasSuffix("/") ? String(resolved.dropLast()) : resolved
    }
}

/// One carry of a copy's agent files in one direction, under the gate and the lock.
private struct Pass {
    let direction: AgentFilesDirection
    let copy: URL
    let source: URL
    let target: URL
    let snapshot: URL
    let staging: URL
    let set: AgentFileSet
    private(set) var carried: [AgentFileChange] = []
    private(set) var merged: [String] = []
    private(set) var conflicts: [AgentFileConflict] = []
    /// Paths this pass decided, so their earlier conflicts are replaced.
    private(set) var decided: Set<String> = []

    init(direction: AgentFilesDirection, copy: URL, base: URL, store: URL, set: AgentFileSet) {
        self.direction = direction
        self.copy = copy
        (source, target) = direction == .toBase ? (copy, base) : (base, copy)
        snapshot = AgentFilesSync.snapshot(in: store)
        staging = store.appending(path: "staging", directoryHint: .isDirectory)
        self.set = set
    }

    /// Carries every file the source changed since the snapshot.
    mutating func run(roots: [String], git: any GitClient) async throws(AgentFilesError) {
        defer { try? FileManager.default.removeItem(at: staging) }
        let old: [String: AgentFileState]
        let new: [String: AgentFileState]
        let there: [String: AgentFileState]
        do {
            old = try AgentFileTree.scan(snapshot, roots: roots, set: set)
            new = try AgentFileTree.scan(source, roots: roots, set: set)
            there = try AgentFileTree.scan(target, roots: roots, set: set)
        } catch {
            throw error == .tooManyFiles ? .tooManyFiles : .failed(String(describing: error))
        }
        for path in Set(old.keys).union(new.keys).sorted() {
            await carry(path, snapshot: old[path], source: new[path], target: there[path], git: git)
        }
    }

    /// Settles the conflict at `path` as the user chose.
    mutating func settle(_ path: String, choice: AgentFileChoice, git: any GitClient) async {
        defer { try? FileManager.default.removeItem(at: staging) }
        let old = AgentFileTree.state(of: path, in: snapshot)
        let new = AgentFileTree.state(of: path, in: source)
        let there = AgentFileTree.state(of: path, in: target)
        decided.insert(path)
        switch choice {
        case .retry:
            await carry(path, snapshot: old, source: new, target: there, git: git)
        case .keepTarget:
            // The source's version becomes the agreed one, so its change is never carried.
            let failure = Self.failure { () throws(AgentFileTree.Failure) in
                try copyOver(path, source: new, target: nil)
            }
            note(path, failure)
        case .useSource:
            let failure = Self.failure { () throws(AgentFileTree.Failure) in
                try copyOver(path, source: new, target: .state(there))
            }
            let done = note(path, failure)
            if done, new != there { carried.append(Self.change(path, source: new, target: there)) }
        case .joinIntoCopy:
            do {
                try await joinIntoCopy(path, git: git)
            } catch {
                conflicts.append(AgentFileConflict(path: path, direction: direction, reason: Self.reason(error)))
            }
        }
    }

    /// Writes the base's changes of `path` into the copy, the lines both changed between conflict markers,
    /// and makes the base's version the agreed one.
    ///
    /// Only text files on both sides join; anything else stays a conflict, as it was.
    private func joinIntoCopy(_ path: String, git: any GitClient) async throws(AgentFileTree.Failure) {
        let base = direction == .toBase ? target : source
        let copyState = AgentFileTree.state(of: path, in: copy)
        let baseState = AgentFileTree.state(of: path, in: base)
        guard let copyState, let baseState, case .file = copyState.kind, case .file = baseState.kind,
            copyState.isText, baseState.isText, let mode = AgentFileTree.mode(of: path, in: copy)
        else { throw .changedMeanwhile }
        let staged = try AgentFileTree.stage(path, from: base, expecting: baseState, into: staging)
        guard case .file(let stagedFile, _) = staged,
            let theirs = FileManager.default.contents(atPath: stagedFile.path(percentEncoded: false)),
            let ours = AgentFileTree.contents(of: path, in: copy)
        else { throw .changedMeanwhile }
        let agreed = AgentFileTree.contents(of: path, in: snapshot) ?? Data()
        let folder = staging.appending(path: "join-" + UUID().uuidString, directoryHint: .isDirectory)
        let sides = ["current", "base", "other"].map { folder.appending(path: $0, directoryHint: .notDirectory) }
        try AgentFileTree.makeFolder(folder)
        let joined: Data
        do {
            for (side, data) in zip(sides, [ours, agreed, theirs]) { try data.write(to: side) }
            let labels = [copy.lastPathComponent, "agreed", base.lastPathComponent]
            joined = try await git.joinFile(
                current: sides[0],
                base: sides[1],
                other: sides[2],
                labels: labels,
                in: copy
            )
        } catch {
            throw .io(error.localizedDescription)
        }
        try AgentFileTree.put(.data(joined, mode: mode), at: path, in: copy, expecting: .state(copyState))
        try AgentFileTree.put(staged, at: path, in: snapshot, expecting: .anything)
    }

    /// The carry's result; the record's conflicts become those still open.
    func finish(into record: inout AgentFilesRecord) -> AgentFilesCarry {
        record.conflicts = record.conflicts.filter { !decided.contains($0.path) } + conflicts
        return AgentFilesCarry(direction: direction, carried: carried, merged: merged, conflicts: record.conflicts)
    }

    private mutating func carry(
        _ path: String,
        snapshot old: AgentFileState?,
        source new: AgentFileState?,
        target there: AgentFileState?,
        git: any GitClient
    ) async {
        let step = AgentFileStep.plan(snapshot: old, source: new, target: there)
        guard step != .skip else { return }
        decided.insert(path)
        switch step {
        case .skip:
            return
        case .adopt:
            let failure = Self.failure { () throws(AgentFileTree.Failure) in
                try copyOver(path, source: new, target: nil)
            }
            note(path, failure)
        case .apply:
            let failure = Self.failure { () throws(AgentFileTree.Failure) in
                try copyOver(path, source: new, target: .state(there))
            }
            let done = note(path, failure)
            if done { carried.append(Self.change(path, source: new, target: there)) }
        case .merge:
            let joined: Bool
            do {
                joined = try await join(path, snapshot: old, source: new, target: there, git: git)
            } catch {
                conflicts.append(AgentFileConflict(path: path, direction: direction, reason: Self.reason(error)))
                return
            }
            guard joined else {
                conflicts.append(AgentFileConflict(path: path, direction: direction, reason: .bothChanged))
                return
            }
            carried.append(AgentFileChange(path: path, kind: .modified))
            merged.append(path)
        case .conflict(let reason):
            conflicts.append(AgentFileConflict(path: path, direction: direction, reason: reason))
        }
    }

    /// Puts the source's version of `path` in the snapshot and, unless `target` is `nil`, in the target
    /// while the target's file is still as expected.
    private func copyOver(_ path: String, source new: AgentFileState?, target: AgentFileTree.Expectation?)
        throws(AgentFileTree.Failure)
    {
        let content = try AgentFileTree.stage(path, from: source, expecting: new, into: staging)
        if let target { try AgentFileTree.put(content, at: path, in: self.target, expecting: target) }
        try AgentFileTree.put(content, at: path, in: snapshot, expecting: .anything)
    }

    /// Joins both sides' line changes of a text file into the target's; false when they overlap.
    private func join(
        _ path: String,
        snapshot old: AgentFileState?,
        source new: AgentFileState?,
        target there: AgentFileState?,
        git: any GitClient
    ) async throws(AgentFileTree.Failure) -> Bool {
        guard let there, case .file = there.kind, let mode = AgentFileTree.mode(of: path, in: target) else {
            return false
        }
        let staged = try AgentFileTree.stage(path, from: source, expecting: new, into: staging)
        guard case .file(let stagedFile, _) = staged,
            let theirs = FileManager.default.contents(atPath: stagedFile.path(percentEncoded: false)),
            let ours = AgentFileTree.contents(of: path, in: target)
        else { throw .changedMeanwhile }
        let agreed = old == nil ? Data() : AgentFileTree.contents(of: path, in: snapshot) ?? Data()
        let folder = staging.appending(path: "merge-" + UUID().uuidString, directoryHint: .isDirectory)
        let sides = ["current", "base", "other"].map { folder.appending(path: $0, directoryHint: .notDirectory) }
        try AgentFileTree.makeFolder(folder)
        let joined: Data?
        do {
            for (side, data) in zip(sides, [ours, agreed, theirs]) { try data.write(to: side) }
            joined = try await git.mergeFile(current: sides[0], base: sides[1], other: sides[2], in: copy)
        } catch {
            throw .io(error.localizedDescription)
        }
        guard let joined else { return false }
        try AgentFileTree.put(.data(joined, mode: mode), at: path, in: target, expecting: .state(there))
        try AgentFileTree.put(staged, at: path, in: snapshot, expecting: .anything)
        return true
    }

    /// The failure of one file's writes; `nil` when they all went.
    private static func failure(_ body: () throws(AgentFileTree.Failure) -> Void) -> AgentFileTree.Failure? {
        do {
            try body()
            return nil
        } catch {
            return error
        }
    }

    /// Leaves `path` as a conflict when its writes failed; true when they went.
    @discardableResult
    private mutating func note(_ path: String, _ failure: AgentFileTree.Failure?) -> Bool {
        guard let failure else { return true }
        conflicts.append(AgentFileConflict(path: path, direction: direction, reason: Self.reason(failure)))
        return false
    }

    private static func reason(_ failure: AgentFileTree.Failure) -> AgentFileConflict.Reason {
        failure == .throughLink ? .throughLink : .changedMeanwhile
    }

    /// How the carry changed the target's file.
    private static func change(_ path: String, source: AgentFileState?, target: AgentFileState?) -> AgentFileChange {
        let kind: AgentFileChange.Kind = source == nil ? .deleted : target == nil ? .added : .modified
        return AgentFileChange(path: path, kind: kind)
    }
}
