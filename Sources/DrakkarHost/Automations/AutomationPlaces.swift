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

/// Where a host keeps its automations and what they leave, in its data folder; the layout the Mac's files have
/// always had.
struct AutomationPlaces: Sendable {
    /// Name of the folder that holds a folder per automation.
    static let folderName = "automations"

    /// The host's data folder.
    let folder: URL

    /// `automations/`.
    var root: URL {
        folder.appending(path: Self.folderName, directoryHint: .isDirectory)
    }

    /// The folder of the automation `slug`.
    func automation(_ slug: String) -> URL {
        root.appending(path: slug, directoryHint: .isDirectory)
    }

    /// A file of the data folder.
    func file(_ name: String) -> URL {
        folder.appending(path: name, directoryHint: .notDirectory)
    }

    /// The ticks, written only on the user's word.
    var ticks: AutomationStateFile<AutomationTicks> {
        AutomationStateFile(
            url: file("automation-enabled.json"),
            versions: TicksVersions.self,
            empty: AutomationTicks()
        )
    }

    /// The approvals, written only on the user's word.
    var approvals: AutomationStateFile<AutomationApprovals> {
        AutomationStateFile(
            url: file("automation-approvals.json"),
            versions: ApprovalsVersions.self,
            empty: AutomationApprovals()
        )
    }

    /// The times, written only by the scheduler.
    var schedule: AutomationStateFile<AutomationScheduleTimes> {
        AutomationStateFile(
            url: file("automation-schedule.json"),
            versions: ScheduleVersions.self,
            empty: AutomationScheduleTimes()
        )
    }

    /// The mode the user chose.
    var mode: AutomationStateFile<AutomationModeContents> {
        AutomationStateFile(
            url: file("automation-mode.json"),
            versions: ModeVersions.self,
            empty: AutomationModeContents()
        )
    }

    /// The versions the scheduler told of, while no window was there to tell them.
    var changeNotices: AutomationStateFile<AutomationChangeNotices> {
        AutomationStateFile(
            url: file("automation-change-notices.json"),
            versions: ChangeNoticesVersions.self,
            empty: AutomationChangeNotices()
        )
    }

    /// The versions the window told of itself: the scheduler's file has one writer.
    var appChangeNotices: AutomationStateFile<AutomationChangeNotices> {
        AutomationStateFile(
            url: file("automation-app-change-notices.json"),
            versions: AppChangeNoticesVersions.self,
            empty: AutomationChangeNotices()
        )
    }

    /// Which agent saved which version through the host's tools, written only by them; the same file as this Mac's,
    /// whose app writes it too: a change is made under its `FileLock`.
    var agentChanges: AutomationStateFile<AgentChanges> {
        AutomationStateFile(url: file("agent-changes.json"), versions: AgentChangesVersions.self, empty: AgentChanges())
    }

    /// Where the trash holds what the host deleted, for an Undo after it starts again.
    var trashed: AutomationStateFile<AutomationTrashedFiles> {
        AutomationStateFile(
            url: file("automation-trashed.json"),
            versions: TrashedVersions.self,
            empty: AutomationTrashedFiles()
        )
    }

    private enum TicksVersions: Int, DataFileVersions {
        case v1 = 1

        static let kind = DataFileKind.userData

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1: nil
            }
        }
    }

    private enum ApprovalsVersions: Int, DataFileVersions {
        case v1 = 1

        static let kind = DataFileKind.userData

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1: nil
            }
        }
    }

    private enum ScheduleVersions: Int, DataFileVersions {
        case v1 = 1

        static let kind = DataFileKind.cache

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1: nil
            }
        }
    }

    private enum ModeVersions: Int, DataFileVersions {
        case v1 = 1

        static let kind = DataFileKind.userData

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1: nil
            }
        }
    }




    private enum TrashedVersions: Int, DataFileVersions {
        case v1 = 1

        static let kind = DataFileKind.userData

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1: nil
            }
        }
    }

    /// The mark that the failures a good run had already made stale went to Archive once, for every automation.
    var staleFailuresSwept: URL {
        file("inbox-stale-failures-swept")
    }

    /// `automation-requests/`, where anything with a shell can write.
    var requests: URL {
        folder.appending(path: "automation-requests", directoryHint: .isDirectory)
    }

    /// `automation-runs/<automation>/<run>/`.
    var runs: URL {
        folder.appending(path: "automation-runs", directoryHint: .isDirectory)
    }

    /// `inbox/<item>.json`.
    var inbox: URL {
        folder.appending(path: "inbox", directoryHint: .isDirectory)
    }

    /// What a run needs only while it lives, outside every automation's folder: it can hold secrets.
    var runFiles: URL {
        folder.appending(path: "automation-run-files", directoryHint: .isDirectory)
    }

    /// The files of one run in ``runFiles``.
    func runFiles(of run: UUID) -> URL {
        runFiles.appending(path: run.uuidString.lowercased(), directoryHint: .isDirectory)
    }

    /// What a run in a process of its own starts from, which the scheduler writes before it starts the process.
    func runStart(of run: UUID) -> URL {
        runFiles(of: run).appending(path: "start.json", directoryHint: .notDirectory)
    }

    /// The lock a run's process holds for its life, with its pid: whoever holds it settles the run.
    func runLock(of run: UUID) -> URL {
        runFiles(of: run).appending(path: "process.lock", directoryHint: .notDirectory)
    }

    /// `automation-run-notices/<run>.json`: the Inbox items a run's process left for a scheduler to tell of.
    var runNotices: URL {
        folder.appending(path: "automation-run-notices", directoryHint: .isDirectory)
    }

    /// The items one run's process left to tell of, in ``runNotices``.
    func runNotices(of run: UUID) -> URL {
        runNotices.appending(path: run.uuidString.lowercased() + ".json", directoryHint: .notDirectory)
    }
}

/// One small JSON file of the host's automation state, with a single writer, `{"version": 1, …}`.
///
/// Each file is read fresh on every use and written by one process only, so a write from one process has nothing of
/// another's to lose.
struct AutomationStateFile<Value: Codable & Sendable>: Sendable {
    let url: URL
    let versions: any DataFileVersions.Type
    /// What the file holds before anything was written to it.
    let empty: Value

    // The process's umask decides its mode: these files hold no secret.
    private var stored: VersionedFile<Value> {
        VersionedFile(url: url, versions: versions, coding: VersionedFileCoding.readable.dates(.iso8601))
    }

    /// The file's value; a missing, unreadable or newer file gives the empty one.
    ///
    /// Losing any of this only asks again: nothing is allowed or ticked, and the schedule counts from now.
    func read(log: DrakkarLog = .silent) -> Value {
        let found = stored.read()
        self.log(found, to: log)
        return found.content ?? empty
    }

    /// Changes the value and writes it in one step.
    ///
    /// A broken file is set aside first, so it can still be fixed by hand; a newer or unreadable one is left as it is.
    ///
    /// - Throws: `AutomationStoreError.writeFailed`.
    func update(log: DrakkarLog = .silent, _ change: (inout Value) -> Void) throws(AutomationStoreError) {
        let file = stored
        let found = file.read()
        self.log(found, to: log)
        let path = url.path(percentEncoded: false)
        var value = empty
        switch found {
        case .content(let content, _):
            value = content
        case .missing:
            break
        case .broken:
            _ = file.setAside()
        case .newer(let version), .older(let version):
            throw .writeFailed(path: path, reason: "It is of version \(version), not \(file.version).")
        case .unreadable(let reason):
            throw .writeFailed(path: path, reason: reason)
        }
        change(&value)
        do throws(VersionedFileError) {
            try file.write(value)
        } catch {
            throw .writeFailed(path: path, reason: error.sentence)
        }
    }

    private func log(_ found: VersionedFile<Value>.Found, to log: DrakkarLog) {
        switch found {
        case .missing, .content:
            return
        case .newer(let version), .older(let version):
            log.error("Automation state of another version", detail: "\(url.lastPathComponent): \(version)")
        case .unreadable(let reason):
            log.error("Unreadable automation state", detail: "\(url.lastPathComponent): \(reason)")
        case .broken(let error):
            log.error("Unreadable automation state", detail: "\(url.lastPathComponent): \(error)")
        }
    }
}

/// The record files of automations and their runs, in the layout they have always had: version 1, which none of them
/// states, 0600.
enum AutomationRecordFile {
    /// The file at `url`, of `versions`, indented with ISO 8601 dates unless `coding` says otherwise.
    static func at<Content, Versions: DataFileVersions>(
        _ url: URL,
        versions: Versions.Type,
        coding: VersionedFileCoding = VersionedFileCoding.readable.dates(.iso8601)
    ) -> VersionedFile<Content> {
        VersionedFile(url: url, versions: versions, stamp: .implied, mode: 0o600, coding: coding)
    }
}

/// The disk operations of automations, with their failures in the store's words.
enum AutomationDisk {
    /// Replaces `file` with `content` in one step; a file of a newer Drakkar is not written over.
    ///
    /// - Throws: `AutomationStoreError.writeFailed`.
    static func write<Content>(_ content: Content, to file: VersionedFile<Content>) throws(AutomationStoreError) {
        do throws(VersionedFileError) {
            try file.write(content)
        } catch {
            throw .writeFailed(path: file.url.path(percentEncoded: false), reason: error.sentence)
        }
    }

    /// Replaces `file` with `data` in one step.
    ///
    /// - Parameters:
    ///   - data: The new content.
    ///   - file: The file.
    ///   - mode: Its mode from its creation on; `nil` for what the process's umask gives.
    ///   - temporaryFolder: Where the temporary file goes, on the same volume; `nil` for next to `file`.
    /// - Throws: `AutomationStoreError.writeFailed`.
    static func write(
        _ data: Data,
        to file: URL,
        mode: mode_t?,
        temporaryFolder: URL? = nil
    ) throws(AutomationStoreError) {
        do {
            try StoredFile.write(data, to: file, mode: mode, temporaryFolder: temporaryFolder)
        } catch {
            throw .writeFailed(path: file.path(percentEncoded: false), reason: error.reason)
        }
    }

    /// Reads a file that is plain and small enough, following no link and waiting on no pipe.
    static func readRegularFile(atPath path: String, limit: Int) -> Data? {
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let file = Descriptor(descriptor)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= limit else { return nil }
        return try? file.rest()
    }

    /// The kind of what is at `url` without following a link, `nil` when nothing is there.
    static func mode(of url: URL) -> mode_t? {
        // Without the trailing `/` of a folder's URL: with it, `lstat` follows a link and reports its target.
        var path = url.path(percentEncoded: false)
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return info.st_mode & S_IFMT
    }

    /// Whether `path` is a folder, following links.
    static func isFolder(_ path: String) -> Bool {
        var info = stat()
        return stat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    /// The names in a folder, none when it cannot be read.
    static func names(in folder: URL) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
    }
}
