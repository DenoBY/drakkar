import DrakkarLocalFiles
import DrakkarModel
import Synchronization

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

/// ``AgentFilesSyncing`` on the record and snapshot the host's `AgentFileCopies` leaves in each copy's gitdir.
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
    /// HEAD reflog entries read for a commit made in the copy.
    static let reflogDepth = 200
    /// Commits made in the copy asked whether HEAD still has them, newest first.
    static let ownCommitLimit = 20
    /// Name of the lock file in the common dir.
    static let lockName = "drakkar-agent-files.lock"
    /// Tries, 100 ms apart, to take the lock another Drakkar holds: a removal waits for the check.
    static let lockTries = 20

    let git: any GitClient
    /// The agents whose files a record names.
    let agents: AgentRegistry
    /// Copies one file as the machine copies: a clone where its disk can.
    private let copyFile: AgentFileTree.FileCopy
    /// Reads and writes the files, hashing them as the machine hashes.
    let tree: AgentFileTree
    private let log: DrakkarLog
    /// One carry or check at a time on this host.
    private let gate = TurnGate()
    private let memory = Memory()

    /// What earlier checks learnt, so a refresh that finds nothing new spawns no git process.
    private final class Memory: Sendable {
        /// What each copy's last check read of git's files without a process, and what it found, by path.
        let quiet = Mutex<[String: (quiet: Quiet, outcome: AgentFilesCheck)]>([:])
        /// The commits each copy's last check read, and what it found, by its path.
        let seen = Mutex<[String: (Seen, AgentFilesCheck)]>([:])
        /// Trial merges, by base commit and copy commit.
        let held = Mutex<[String: Bool]>([:])
    }

    private struct Seen: Hashable {
        var head: String
        var baseTip: String
        var record: AgentFilesRecord
        var mergedTip: String?
    }

    /// Creates the sync of the host's disk.
    ///
    /// - Parameters:
    ///   - platform: The machine: its programs, copies and log.
    ///   - agents: The agents whose files a record names.
    package init(platform: any HostPlatform, agents: AgentRegistry) {
        self.init(
            git: CLIGitClient(runner: platform.processes, trash: { try platform.trash($0) }, log: platform.log),
            platform: platform,
            agents: agents
        )
    }

    /// Creates the sync with its own git, such as one that counts the processes it runs or a demo's.
    package init(git: any GitClient, platform: any HostPlatform, agents: AgentRegistry) {
        self.git = git
        self.agents = agents
        log = platform.log
        copyFile = { source, destination in platform.copy(source, to: destination) { _ in .proceed } == nil }
        tree = AgentFileTree(sha256: platform.sha256)
    }

    // MARK: - Reading

    package func record(of copy: URL) async -> AgentFilesRecord? {
        guard let store = try? await storeFolder(of: copy) else { return nil }
        return Self.readRecord(in: store)
    }

    package func summary(of copy: URL) async -> AgentFilesReading {
        await gate.run { () async -> AgentFilesReading in
            let store: URL
            do throws(AgentFilesError) {
                store = try await storeFolder(of: copy)
            } catch {
                return .failed(reason: ErrorText.of(error))
            }
            guard let record = Self.readRecord(in: store) else {
                // One a newer Drakkar wrote, or a broken one, may stand for edits: unread, not none.
                guard !Self.hasRecordFile(in: store) else {
                    return .failed(reason: "its synced files record could not be read")
                }
                return .notSynced
            }
            let set = Self.fileSet(of: record, agents: agents)
            let base = URL(filePath: record.base, directoryHint: .isDirectory)
            let roots = record.roots
            let folders: [(side: AgentFileUnreadable.Side, folder: URL)] = [
                (.workspace, copy), (.base, base), (.snapshot, Self.snapshot(in: store)),
            ]
            var scans: [AgentFileTree.Scan] = []
            do throws(AgentFileTree.Failure) {
                for (_, folder) in folders { scans.append(try tree.read(folder, roots: roots, set: set)) }
            } catch {
                return .failed(reason: Self.describe(error))
            }
            let (copied, based, snapshot) = (scans[0], scans[1], scans[2])
            let unreadable = Self.unreadable(of: scans)
            // A file one side cannot read would look deleted on it, and its change in the other would
            // look like one to carry.
            let readable = { (scan: AgentFileTree.Scan) in
                scan.found.filter { found in !unreadable.contains { PathKey.isWithin(found.key, $0) } }
            }
            var named: [AgentFileUnreadable] = []
            for (side, scan) in zip(folders, scans) {
                for (path, reason) in scan.unreadable.sorted(by: { $0.key < $1.key }) {
                    named.append(AgentFileUnreadable(path: path, side: side.side, folder: side.folder, reason: reason))
                }
            }
            // By path; one path's sides in the order of `folders`, which the sort keeps.
            named.sort { $0.path < $1.path }
            return .read(
                AgentFilesSummary(
                    base: base,
                    roots: roots,
                    copyChanges: AgentFileChange.changes(from: readable(snapshot), to: readable(copied)),
                    baseChanges: AgentFileChange.changes(from: readable(snapshot), to: readable(based)),
                    conflicts: record.conflicts,
                    unreadable: named
                )
            )
        }
    }

    package func copyChanges(of copy: URL) async throws(AgentFilesError) -> [AgentFileChange]? {
        try await gate.run { () async throws(AgentFilesError) -> [AgentFileChange]? in
            let store = try await storeFolder(of: copy)
            guard let record = Self.readRecord(in: store) else {
                // One a newer Drakkar wrote, or a broken one, may stand for edits: unread, not none.
                guard !Self.hasRecordFile(in: store) else { throw .failed("its synced files record could not be read") }
                return nil
            }
            let set = Self.fileSet(of: record, agents: agents)
            do throws(AgentFileTree.Failure) {
                let snapshot = try tree.scan(Self.snapshot(in: store), roots: record.roots, set: set)
                let copied = try tree.scan(copy, roots: record.roots, set: set)
                return AgentFileChange.changes(from: snapshot, to: copied)
            } catch {
                throw error == .tooManyFiles ? .tooManyFiles : .failed(AgentFilesSync.describe(error))
            }
        }
    }

    package func versions(of path: String, copy: URL) async -> AgentFileVersions? {
        guard let store = try? await storeFolder(of: copy), let record = Self.readRecord(in: store),
            Self.fileSet(of: record, agents: agents).carries(path)
        else { return nil }
        let base = URL(filePath: record.base, directoryHint: .isDirectory)
        return AgentFileVersions(
            snapshot: AgentFileTree.contents(of: path, in: Self.snapshot(in: store)),
            copy: AgentFileTree.contents(of: path, in: copy),
            base: AgentFileTree.contents(of: path, in: base)
        )
    }

    // MARK: - Checking

    package func check(_ copy: URL, base: AgentFilesBase, mergedTip: String?) async -> AgentFilesCheck {
        await gate.run { await checkInGate(copy, base: base, mergedTip: mergedTip) }
    }

    private func checkInGate(_ copy: URL, base: AgentFilesBase, mergedTip: String?) async -> AgentFilesCheck {
        let store: URL
        do throws(AgentFilesError) {
            store = try await storeFolder(of: copy)
        } catch {
            return .failed
        }
        guard var record = Self.readRecord(in: store) else {
            // One a newer Drakkar wrote, or a broken one, may stand for edits: unread, not none.
            return Self.hasRecordFile(in: store) ? .unreadRecord : .notSynced
        }
        do throws(AgentFilesError) {
            try await takeOver(&record, of: copy, base: base, store: store)
        } catch {
            return .failed
        }
        guard Self.samePlace(record.base, base.folder) else { return .elsewhere(record.conflicts) }
        // Without git there is no merge to see: its files go only when asked (Carry).
        guard WorkspaceNotes.folder(of: copy) == nil else { return .unchanged(record.conflicts) }
        // Before the memory of checks: a path comes back readable without any commit moving.
        let caughtUp = await catchUpSkipped(copy, base: base.folder, store: store, record: &record)
        await dropSettled(copy, base: base.folder, store: store, record: &record)
        let outcome = await checkCommits(copy, base: base, mergedTip: mergedTip, store: store, record: record)
        if case .carried = outcome { return outcome }
        return caughtUp.map(AgentFilesCheck.carried) ?? outcome
    }

    /// Makes `base` the record's base when the record names the parent workspace `base` replaces, one
    /// deleted or merged away: the copy merges into `base` now, and nothing else can take its edits.
    ///
    /// The snapshot stays the agreed version: the copy's edits since are still its own and go to `base`
    /// with its next merge, and where `base` differs from it, as its own edits, the two join file by file.
    /// The conflicts left open go: they were with the base that is gone, and Merge compares the files with
    /// `base` anew.
    private func takeOver(_ record: inout AgentFilesRecord, of copy: URL, base: AgentFilesBase, store: URL)
        async throws(AgentFilesError)
    {
        // By path: a workspace made later at the gone parent's path is not where the copy's files belong.
        guard let gone = base.replacing, Self.samePlace(record.base, gone), !Self.samePlace(record.base, base.folder)
        else { return }
        let fork = try await gitCall { () async throws -> String? in
            let head = try await git.revision("HEAD", in: copy)
            let baseTip = try await git.revision(base.ref, in: base.folder)
            guard let head, let baseTip else { return nil }
            return try await git.mergeBase(head, baseTip, in: copy)
        }
        let folder = PathKey.real(standardizing: base.folder)
        // Without the fork every base commit would look new and be brought into the copy at once.
        guard let fork else { return }
        record.base = folder
        // Base commits the copy already holds are not ones to bring in.
        record.baseTip = fork
        // Nothing went to `base` yet: the copy's own commits so far count for its next merge there.
        record.copyTip = nil
        record.aheadTip = nil
        record.conflicts = []
        record.skipped[AgentFilesDirection.fromBase.rawValue] = nil
        try Self.writeRecord(record, in: store)
        log.info("Agent files of a copy whose base is gone now go to another folder", detail: folder)
    }

    /// Carries the paths earlier carries set aside unread (``AgentFilesRecord/skipped``), each in its own
    /// direction, and nothing else: an edit made since the merge waits for the next one.
    ///
    /// - Returns: The carry that wrote a file or left a new conflict, the first one in
    ///   ``AgentFilesDirection/toBase``, `fromBase` order; `nil` when none did.
    private func catchUpSkipped(_ copy: URL, base: URL, store: URL, record: inout AgentFilesRecord) async
        -> AgentFilesCarry?
    {
        var reported: AgentFilesCarry?
        for direction in [AgentFilesDirection.toBase, .fromBase] {
            guard let paths = record.skipped[direction.rawValue], !paths.isEmpty else { continue }
            let before = record
            do {
                let carry = try await carryLocked(
                    direction,
                    copy: copy,
                    base: base,
                    record: &record,
                    store: store,
                    only: paths
                )
                if record != before { try Self.writeRecord(record, in: store) }
                if reported == nil, !carry.carried.isEmpty || record.conflicts != before.conflicts { reported = carry }
            } catch {
                log.error("Carrying unread agent files failed", error: error)
                record = before
            }
        }
        return reported
    }

    /// Closes the conflicts whose file is the same on both sides now, as when the user copied one over the other:
    /// that version becomes the agreed one.
    private func dropSettled(_ copy: URL, base: URL, store: URL, record: inout AgentFilesRecord) async {
        guard !record.conflicts.isEmpty else { return }
        let before = record
        var pass = Pass(
            direction: .toBase,
            copy: copy,
            base: base,
            store: store,
            record: record,
            agents: agents,
            copyFile: copyFile,
            tree: tree
        )
        let same = Set(record.conflicts.map(\.path)).filter(pass.isSame)
        guard !same.isEmpty else { return }
        do throws(AgentFilesError) {
            record = try await withLock(of: copy) { () async throws(AgentFilesError) -> AgentFilesRecord in
                var settled = before
                pass.agree(on: same.sorted())
                _ = pass.finish(into: &settled)
                try Self.writeRecord(settled, in: store)
                return settled
            }
        } catch {
            log.error("Closing settled agent file conflicts failed", error: error)
        }
    }

    /// Checks whether a merge either way happened since the last sync and carries the files when one did.
    private func checkCommits(
        _ copy: URL,
        base: AgentFilesBase,
        mergedTip: String?,
        store: URL,
        record: AgentFilesRecord
    ) async -> AgentFilesCheck {
        let key = PathKey.real(standardizing: copy)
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
        let key = PathKey.real(standardizing: copy)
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
            log.error("Syncing agent files failed", error: error)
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
                .flatMap({ String(data: $0, encoding: .utf8) })?.trimming(.whitespacesAndNewlines)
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
                .flatMap({ String(data: $0, encoding: .utf8) })?.trimming(.whitespacesAndNewlines),
            !text.isEmpty
        else { return nil }
        let common =
            text.hasPrefix("/") ? URL(filePath: text, directoryHint: .isDirectory) : gitdir.appending(path: text)
        return common.standardizedFileURL
    }

    /// The file's identity and time of change, or that it is absent.
    ///
    /// A file as small as a ref adds its text: a move rewrites it at the same size, and Linux gives a freed inode out
    /// again and keeps the time by the tick, so two moves within one tick can leave the same inode, size and time.
    private static func stamp(_ file: URL) -> String {
        let path = file.path(percentEncoded: false)
        var info = stat()
        guard lstat(path, &info) == 0 else { return path + " absent" }
        #if canImport(Darwin)
            let time = info.st_mtimespec
        #else
            let time = info.st_mtim
        #endif
        let stamp = "\(path) \(info.st_ino) \(info.st_size) \(time.tv_sec).\(time.tv_nsec)"
        guard info.st_size <= refSizeLimit, let text = FileManager.default.contents(atPath: path) else { return stamp }
        return stamp + " " + text.lossyUTF8
    }

    /// The largest file whose text goes into its stamp: a loose ref, not `packed-refs`.
    static let refSizeLimit = 256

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
            var record = try Self.recordToCarry(in: store)
            try await takeOver(&record, of: copy, base: base, store: store)
            guard Self.samePlace(record.base, base.folder) else { throw .elsewhere(base: record.base) }
            let carry = try await carryLocked(direction, copy: copy, base: base.folder, record: &record, store: store)
            try Self.writeRecord(record, in: store)
            return carry
        }
    }

    package func resolve(_ conflict: AgentFileConflict, copy: URL, base: AgentFilesBase)
        async throws(AgentFilesError) -> AgentFilesCarry
    {
        try await gate.run { () async throws(AgentFilesError) -> AgentFilesCarry in
            let store = try await storeFolder(of: copy)
            var record = try Self.recordToCarry(in: store)
            try await takeOver(&record, of: copy, base: base, store: store)
            guard Self.samePlace(record.base, base.folder) else { throw .elsewhere(base: record.base) }
            guard record.conflicts.contains(conflict) else { throw .noConflict }
            let pass = Pass(
                direction: conflict.direction,
                copy: copy,
                base: base.folder,
                store: store,
                record: record,
                agents: agents,
                copyFile: copyFile,
                tree: tree
            )
            let carry = try await settle([conflict.path], in: pass, record: &record)
            try Self.writeRecord(record, in: store)
            return carry
        }
    }

    package func joinIntoCopy(_ paths: [String], copy: URL, base: AgentFilesBase) async throws(AgentFilesError)
        -> AgentFilesCarry
    {
        try await gate.run { () async throws(AgentFilesError) -> AgentFilesCarry in
            let store = try await storeFolder(of: copy)
            var record = try Self.recordToCarry(in: store)
            try await takeOver(&record, of: copy, base: base, store: store)
            guard Self.samePlace(record.base, base.folder) else { throw .elsewhere(base: record.base) }
            let pass = Pass(
                direction: .toBase,
                copy: copy,
                base: base.folder,
                store: store,
                record: record,
                agents: agents,
                copyFile: copyFile,
                tree: tree
            )
            let set = Self.fileSet(of: record, agents: agents)
            let carry = try await settle(paths.filter(set.carries), in: pass, record: &record)
            try Self.writeRecord(record, in: store)
            return carry
        }
    }

    package func resolveForMerge(_ resolutions: [AgentFileResolution], copy: URL, base: AgentFilesBase)
        async throws(AgentFilesError) -> [String]
    {
        try await gate.run { () async throws(AgentFilesError) -> [String] in
            let store = try await storeFolder(of: copy)
            var record = try Self.recordToCarry(in: store)
            try await takeOver(&record, of: copy, base: base, store: store)
            guard Self.samePlace(record.base, base.folder) else { throw .elsewhere(base: record.base) }
            let set = Self.fileSet(of: record, agents: agents)
            let write = try await withLock(of: copy) { () async throws(AgentFilesError) -> MergeWrite in
                writeForMerge(resolutions, set: set, copy: copy, base: base.folder, store: store)
            }
            if !write.written.isEmpty {
                let written = Set(write.written)
                record.conflicts.removeAll { written.contains($0.path) }
                record.marked.removeAll { written.contains($0) }
                try Self.writeRecord(record, in: store)
            }
            if let failure = write.failure { throw failure }
            return write.changed
        }
    }

    /// What ``resolveForMerge(_:copy:base:)`` wrote of the choices.
    private struct MergeWrite: Sendable {
        /// The files written whole: the copy's file and the snapshot's.
        var written: [String] = []
        /// The files whose copy or base is no longer the one their choice was made against.
        var changed: [String] = []
        /// Why the writes stopped short, `nil` when they did not.
        var failure: AgentFilesError?
    }

    /// One choice checked against the copy and the base, with the base's version staged as the agreed one.
    private struct ReadyChoice {
        var resolution: AgentFileResolution
        /// The copy's file the write replaces.
        var there: AgentFileState?
        var agreed: AgentFileTree.Content
    }

    /// Writes each choice, under the carry lock the caller holds: every file is checked, and the base's
    /// version staged, before any is written.
    ///
    /// A copy's file that already holds its choice counts as unchanged: a write cut short, or a merge that
    /// failed after it, is written again.
    private func writeForMerge(
        _ resolutions: [AgentFileResolution],
        set: AgentFileSet,
        copy: URL,
        base: URL,
        store: URL
    ) -> MergeWrite {
        let staging = store.appending(path: "staging", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: staging) }
        var ready: [ReadyChoice] = []
        var changed: [String] = []
        for resolution in resolutions {
            do throws(AgentFileTree.Failure) {
                if let choice = try prepare(resolution, set: set, copy: copy, base: base, staging: staging) {
                    ready.append(choice)
                } else {
                    changed.append(resolution.path)
                }
            } catch {
                return MergeWrite(failure: .failed(AgentFilesSync.describe(error)))
            }
        }
        guard changed.isEmpty else { return MergeWrite(changed: changed) }
        var write = MergeWrite()
        for choice in ready {
            do throws(AgentFileTree.Failure) {
                try put(choice, copy: copy, base: base, store: store)
                write.written.append(choice.resolution.path)
            } catch .changedMeanwhile {
                // Its file changed in the moment since the check: the ones before it stay written, as recorded.
                write.changed = [choice.resolution.path]
                return write
            } catch {
                write.failure = .failed(AgentFilesSync.describe(error))
                return write
            }
        }
        return write
    }

    /// Checks one choice against the copy's and the base's file and stages the base's as the agreed one.
    ///
    /// - Returns: `nil` when either file is no longer the one the choice was made against.
    /// - Throws: `AgentFileTree.Failure` when the file cannot be written as it is, as through a link.
    private func prepare(
        _ resolution: AgentFileResolution,
        set: AgentFileSet,
        copy: URL,
        base: URL,
        staging: URL
    ) throws(AgentFileTree.Failure) -> ReadyChoice? {
        let path = resolution.path
        guard set.carries(path) else { return nil }
        guard !AgentFileTree.passesThroughLink(path, in: copy) else { throw .throughLink }
        let inCopy = AgentFileTree.contents(of: path, in: copy)
        guard inCopy == resolution.copy || inCopy == resolution.contents else { return nil }
        let there = tree.state(of: path, in: copy)
        let agreed: AgentFileTree.Content
        do throws(AgentFileTree.Failure) {
            agreed = try tree.stage(
                path,
                from: base,
                expecting: tree.state(of: path, in: base),
                into: staging,
                copy: copyFile
            )
        } catch .changedMeanwhile {
            return nil
        }
        // The staged bytes, not the base's file, which may change after they were taken.
        guard Self.bytes(of: agreed) == resolution.base else { return nil }
        return ReadyChoice(resolution: resolution, there: there, agreed: agreed)
    }

    /// The bytes `content` puts in place: a file's, or the path a link holds.
    private static func bytes(of content: AgentFileTree.Content) -> Data? {
        switch content {
        case .file(let url, _): try? Data(contentsOf: url)
        case .link(let destination): Data(destination.utf8)
        case .data(let data, _): data
        case .absent: nil
        }
    }

    /// Puts the chosen content of one file in the copy, then the base's version in the snapshot.
    ///
    /// The copy's file keeps its permission bits, or takes the base's for a file it had none of. The copy
    /// goes first: cut short between the two, the file stays a conflict rather than carrying the copy's old
    /// version over the base's.
    private func put(_ choice: ReadyChoice, copy: URL, base: URL, store: URL) throws(AgentFileTree.Failure) {
        let path = choice.resolution.path
        let content: AgentFileTree.Content =
            choice.resolution.contents.map { contents in
                let mode = AgentFileTree.mode(of: path, in: copy) ?? AgentFileTree.mode(of: path, in: base) ?? 0o644
                return .data(contents, mode: mode)
            } ?? .absent
        try tree.put(content, at: path, in: copy, expecting: .state(choice.there), copy: copyFile)
        try tree.put(choice.agreed, at: path, in: Self.snapshot(in: store), expecting: .anything, copy: copyFile)
    }

    /// Joins the base's edits of each of `paths` into the copy in `pass`, under the repository's carry lock.
    private func settle(_ paths: [String], in pass: Pass, record: inout AgentFilesRecord)
        async throws(AgentFilesError) -> AgentFilesCarry
    {
        var current = record
        let carry = try await withLock(of: pass.copy) { () async throws(AgentFilesError) -> AgentFilesCarry in
            var pass = pass
            for path in paths { await pass.settle(path, git: git) }
            return pass.finish(into: &current)
        }
        record = current
        return carry
    }

    // MARK: - The carry

    /// Carries every agent file the source changed in `direction`, or only `paths` when given.
    private func carryLocked(
        _ direction: AgentFilesDirection,
        copy: URL,
        base: URL,
        record: inout AgentFilesRecord,
        store: URL,
        only paths: [String]? = nil
    ) async throws(AgentFilesError) -> AgentFilesCarry {
        let roots = record.roots
        var current = record
        let carry = try await withLock(of: copy) { () async throws(AgentFilesError) -> AgentFilesCarry in
            var pass = Pass(
                direction: direction,
                copy: copy,
                base: base,
                store: store,
                record: current,
                agents: agents,
                copyFile: copyFile,
                tree: tree
            )
            if let paths {
                try await pass.run(paths: paths, roots: roots, git: git)
            } else {
                try await pass.run(roots: roots, git: git)
            }
            return pass.finish(into: &current)
        }
        record = current
        if !carry.isEmpty {
            log.info(
                "Carried \(carry.carried.count) agent files \(direction.rawValue), \(carry.conflicts.count) conflicts"
            )
        }
        if let aside = record.skipped[direction.rawValue] {
            log.info("Set aside \(aside.count) unreadable agent files \(direction.rawValue)")
        }
        return carry
    }

    /// Runs `body` under the repository's carry lock, which another Drakkar on the same repository takes too.
    private func withLock<T: Sendable>(
        of copy: URL,
        _ body: () async throws(AgentFilesError) -> T
    ) async throws(AgentFilesError) -> T {
        // A workspace's folder without git is its own: no other worktree shares its lock.
        let common: URL
        if let notes = WorkspaceNotes.folder(of: copy) {
            try? FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
            common = notes
        } else {
            common = try await gitCall { try await git.commonDir(in: copy) }
        }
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
        if let notes = WorkspaceNotes.folder(of: copy) {
            return notes.appending(path: AgentFilesRecord.folderName, directoryHint: .isDirectory)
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

    /// Every path one of `scans` could not read.
    static func unreadable(of scans: [AgentFileTree.Scan]) -> Set<String> {
        scans.reduce(into: Set<String>()) { paths, scan in paths.formUnion(scan.unreadable.keys) }
    }

    static func describe(_ failure: AgentFileTree.Failure) -> String {
        switch failure {
        case .tooManyFiles: "more than \(AgentFileTree.fileLimit) synced files"
        case .io(let message): message
        case .throughLink: "a folder on the way is a link"
        case .changedMeanwhile: "a file changed meanwhile"
        }
    }

    func gitCall<T>(_ body: () async throws -> T) async throws(AgentFilesError) -> T {
        do {
            return try await body()
        } catch {
            throw .failed(ErrorText.of(error))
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

    /// The record in `store` for a carry or a settle the user asked for.
    ///
    /// - Throws: `AgentFilesError.notSynced` without a record, `.failed` for one that does not decode.
    static func recordToCarry(in store: URL) throws(AgentFilesError) -> AgentFilesRecord {
        if let record = readRecord(in: store) { return record }
        // One a newer Drakkar wrote, or a broken one, may stand for edits: unread, not none.
        guard !hasRecordFile(in: store) else { throw .failed("its synced files record could not be read") }
        throw .notSynced
    }

    /// True when the record's file is there, whether it decodes or not.
    static func hasRecordFile(in store: URL) -> Bool {
        let file = store.appending(path: AgentFilesRecord.fileName, directoryHint: .notDirectory)
        var info = stat()
        return lstat(file.path(percentEncoded: false), &info) == 0
    }

    static func writeRecord(_ record: AgentFilesRecord, in store: URL) throws(AgentFilesError) {
        let file = store.appending(path: AgentFilesRecord.fileName, directoryHint: .notDirectory)
        do {
            try AtomicFile.write(record.encoded(), to: file)
        } catch {
            throw .failed(ErrorText.of(error))
        }
    }

    /// The files a copy syncs: the roots its record took, whatever the project's list says now, with what
    /// the agents never carry (``AgentRegistry/fileSet(syncing:)``), whichever agent the record names.
    static func fileSet(of record: AgentFilesRecord, agents: AgentRegistry) -> AgentFileSet {
        (agents.fileSet(syncing: record.roots)
            ?? AgentFileSet(agent: record.agent, reader: record.agent, roots: [], neverCarried: []))
            .with(roots: record.roots)
    }

    /// True when `recorded` and `folder` are one folder, links resolved.
    static func samePlace(_ recorded: String, _ folder: URL) -> Bool {
        PathKey.real(standardizing: URL(filePath: recorded)) == PathKey.real(standardizing: folder)
    }
}

/// One carry of a copy's agent files in one direction, under the gate and the lock.
private struct Pass {
    let direction: AgentFilesDirection
    /// Copies one file as the machine copies.
    let copyFile: AgentFileTree.FileCopy
    let tree: AgentFileTree
    let copy: URL
    let source: URL
    let target: URL
    let snapshot: URL
    let staging: URL
    let set: AgentFileSet
    /// Files the base's lines were joined into between conflict markers (``AgentFilesRecord/marked``).
    let marked: Set<String>
    private(set) var carried: [AgentFileChange] = []
    private(set) var merged: [String] = []
    private(set) var conflicts: [AgentFileConflict] = []
    /// Paths this pass decided, so their earlier conflicts are replaced.
    private(set) var decided: Set<String> = []
    /// Paths that got the base's lines between conflict markers in this pass.
    private(set) var joined: [String] = []
    /// Paths this pass set aside unread (``AgentFilesRecord/skipped``); `nil` for a pass that only
    /// settles conflicts, which leaves the record's as they are.
    private(set) var skipped: [String]?

    init(
        direction: AgentFilesDirection,
        copy: URL,
        base: URL,
        store: URL,
        record: AgentFilesRecord,
        agents: AgentRegistry,
        copyFile: @escaping AgentFileTree.FileCopy,
        tree: AgentFileTree
    ) {
        self.direction = direction
        self.copyFile = copyFile
        self.tree = tree
        self.copy = copy
        (source, target) = direction == .toBase ? (copy, base) : (base, copy)
        snapshot = AgentFilesSync.snapshot(in: store)
        staging = store.appending(path: "staging", directoryHint: .isDirectory)
        set = AgentFilesSync.fileSet(of: record, agents: agents)
        marked = Set(record.marked)
    }

    /// The snapshot, the source and the target as one read found them.
    private struct Sides {
        let snapshot: AgentFileTree.Scan
        let source: AgentFileTree.Scan
        let target: AgentFileTree.Scan
        /// Every path one of them could not read.
        let unreadable: Set<String>
    }

    /// Carries every file the source changed since the snapshot.
    ///
    /// A path that any of the three sides could not read, itself or a folder above it, is set aside in
    /// ``skipped``: unreadable never reads as missing or unchanged, so the carry neither writes nor
    /// deletes it in the target or the snapshot, whatever the other sides hold. The source's and the
    /// snapshot's unreadable paths are set aside too, as a change may hide in them.
    mutating func run(roots: [String], git: any GitClient) async throws(AgentFilesError) {
        defer { try? FileManager.default.removeItem(at: staging) }
        let sides = try read(roots)
        let paths = Set(sides.snapshot.found.keys).union(sides.source.found.keys)
            .union(sides.snapshot.unreadable.keys).union(sides.source.unreadable.keys)
        await carry(paths.sorted(), of: sides, git: git)
    }

    /// Carries `paths` alone, those an earlier run set aside, now that the sides may read them.
    ///
    /// No other path is looked at, even one the source changed since: it waits for the next merge. Only a
    /// folder set aside takes the files in it (``within(_:of:)``). A path still unreadable on a side, itself
    /// or a folder above it, stays set aside.
    mutating func run(paths: [String], roots: [String], git: any GitClient) async throws(AgentFilesError) {
        defer { try? FileManager.default.removeItem(at: staging) }
        let sides = try read(roots)
        await carry(Self.within(paths, of: sides).sorted(), of: sides, git: git)
    }

    /// `paths` and, below each one every side reads now, the paths the snapshot or the source holds there,
    /// read or not.
    ///
    /// A folder set aside stands for the files in it, as only files carry. What it held at the merge is
    /// unknown, so edits made in it since go too. The target's own files there are left out: one that
    /// neither the snapshot nor the source holds has nothing to carry, and a file the source deleted is
    /// the snapshot's. A folder still unread stays itself, not its last known files.
    private static func within(_ paths: [String], of sides: Sides) -> Set<String> {
        let held = [sides.snapshot, sides.source].flatMap { Array($0.found.keys) + Array($0.unreadable.keys) }
        var within = Set(paths)
        for path in paths where !sides.unreadable.contains(where: { PathKey.isWithin(path, $0) }) {
            within.formUnion(held.filter { PathKey.isWithin($0, path) })
        }
        return within
    }

    private func read(_ roots: [String]) throws(AgentFilesError) -> Sides {
        do throws(AgentFileTree.Failure) {
            let old = try tree.read(snapshot, roots: roots, set: set)
            let new = try tree.read(source, roots: roots, set: set)
            let there = try tree.read(target, roots: roots, set: set)
            let unreadable = AgentFilesSync.unreadable(of: [old, new, there])
            return Sides(snapshot: old, source: new, target: there, unreadable: unreadable)
        } catch {
            throw error == .tooManyFiles ? .tooManyFiles : .failed(AgentFilesSync.describe(error))
        }
    }

    /// Carries each of `paths` that every side read, and sets the others aside.
    private mutating func carry(_ paths: [String], of sides: Sides, git: any GitClient) async {
        var aside: [String] = []
        for path in paths {
            guard !sides.unreadable.contains(where: { PathKey.isWithin(path, $0) }) else {
                aside.append(path)
                continue
            }
            await carry(
                path,
                snapshot: sides.snapshot.found[path],
                source: sides.source.found[path],
                target: sides.target.found[path],
                git: git
            )
        }
        skipped = aside
    }

    /// True when the source and the target hold the same file at `path`.
    func isSame(_ path: String) -> Bool {
        guard let state = tree.state(of: path, in: source) else { return false }
        return state == tree.state(of: path, in: target)
    }

    /// Makes the version both sides hold of each of `paths` the agreed one; a path that differs again is left as it is.
    mutating func agree(on paths: [String]) {
        defer { try? FileManager.default.removeItem(at: staging) }
        for path in paths where isSame(path) {
            let failure = Self.failure { () throws(AgentFileTree.Failure) in
                try copyOver(path, source: tree.state(of: path, in: source), target: nil)
            }
            if failure == nil { decided.insert(path) }
        }
    }

    /// Settles the conflict at `path` by joining the base's edits into the copy; a file that does not join
    /// stays a conflict, for the reason the join gave.
    mutating func settle(_ path: String, git: any GitClient) async {
        defer { try? FileManager.default.removeItem(at: staging) }
        decided.insert(path)
        do {
            try await joinIntoCopy(path, git: git)
            joined.append(path)
        } catch {
            conflicts.append(AgentFileConflict(path: path, direction: direction, reason: Self.reason(error)))
        }
    }

    /// Writes the base's changes of `path` into the copy, the lines both changed between conflict markers,
    /// and makes the base's version the agreed one.
    ///
    /// Only text files on both sides join; anything else stays a conflict, as it was.
    private func joinIntoCopy(_ path: String, git: any GitClient) async throws(AgentFileTree.Failure) {
        let base = direction == .toBase ? target : source
        let copyState = tree.state(of: path, in: copy)
        let baseState = tree.state(of: path, in: base)
        guard let copyState, let baseState, case .file = copyState.kind, case .file = baseState.kind,
            copyState.isText, baseState.isText, let mode = AgentFileTree.mode(of: path, in: copy)
        else { throw .changedMeanwhile }
        let staged = try tree.stage(path, from: base, expecting: baseState, into: staging, copy: copyFile)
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
            throw .io(ErrorText.of(error))
        }
        try tree.put(.data(joined, mode: mode), at: path, in: copy, expecting: .state(copyState), copy: copyFile)
        try tree.put(staged, at: path, in: snapshot, expecting: .anything, copy: copyFile)
    }

    /// The carry's result; the record's conflicts become those still open.
    func finish(into record: inout AgentFilesRecord) -> AgentFilesCarry {
        record.conflicts = record.conflicts.filter { !decided.contains($0.path) } + conflicts
        // A file carried into the base went as its copy had it: it no longer waits on its markers. One
        // carried from the base may keep them, its other lines joined.
        let carriedPaths = direction == .toBase ? Set(carried.map(\.path)) : []
        let stillMarked = record.marked.filter { !carriedPaths.contains($0) && !joined.contains($0) }
        record.marked = stillMarked + joined
        if let skipped { record.skipped[direction.rawValue] = skipped.isEmpty ? nil : skipped }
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
        if step == .apply || step == .merge, bringsMarkers(path, source: new) {
            conflicts.append(AgentFileConflict(path: path, direction: direction, reason: .markers))
            return
        }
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

    /// True when writing the source's `path` into the base would bring it the markers of a conflict
    /// Drakkar's join wrote into the copy (``joinIntoCopy(_:git:)``) and nobody settled yet.
    ///
    /// Only a file the record marks counts, and only a conflict with the join's labels, so a document
    /// quoting a conflict of its own goes. The copy staged here is checked: it is the version `new`, the
    /// one the write takes. A file grown past ``AgentFileSet/textLimit`` is checked too: it would go whole.
    private func bringsMarkers(_ path: String, source new: AgentFileState?) -> Bool {
        guard direction == .toBase, marked.contains(path), let new, case .file = new.kind,
            case .file(let staged, _)? = try? tree.stage(
                path,
                from: source,
                expecting: new,
                into: staging,
                copy: copyFile
            )
        else { return false }
        let file = staged.path(percentEncoded: false)
        defer { unlink(file) }
        guard let data = FileManager.default.contents(atPath: file) else { return false }
        return ConflictMarkers.wholeConflict(in: data, ours: copy.lastPathComponent, theirs: target.lastPathComponent)
    }

    /// Puts the source's version of `path` in the snapshot and, unless `target` is `nil`, in the target
    /// while the target's file is still as expected.
    private func copyOver(_ path: String, source new: AgentFileState?, target: AgentFileTree.Expectation?)
        throws(AgentFileTree.Failure)
    {
        let content = try tree.stage(path, from: source, expecting: new, into: staging, copy: copyFile)
        if let target { try tree.put(content, at: path, in: self.target, expecting: target, copy: copyFile) }
        try tree.put(content, at: path, in: snapshot, expecting: .anything, copy: copyFile)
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
        let staged = try tree.stage(path, from: source, expecting: new, into: staging, copy: copyFile)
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
            throw .io(ErrorText.of(error))
        }
        guard let joined else { return false }
        try tree.put(.data(joined, mode: mode), at: path, in: target, expecting: .state(there), copy: copyFile)
        try tree.put(staged, at: path, in: snapshot, expecting: .anything, copy: copyFile)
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
