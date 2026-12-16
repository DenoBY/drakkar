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
        SharedAutomationFiles(folder: folder).changeNotices
    }

    /// The versions the window told of itself.
    var appChangeNotices: AutomationStateFile<AutomationChangeNotices> {
        SharedAutomationFiles(folder: folder).appChangeNotices
    }

    /// Which agent saved which version through the host's tools; this Mac's app writes it too.
    var agentChanges: AutomationStateFile<AgentChanges> {
        SharedAutomationFiles(folder: folder).agentChanges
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

/// The record files of automations and their runs, in the layout they have always had: version 1, which none of them
/// states, 0600.
enum AutomationRecordFile {
    /// The file at `url`, of `versions`, indented with ISO 8601 dates unless `coding` says otherwise.
    static func at<Content, Versions: DataFileVersions>(
        _ url: URL,
        versions: Versions.Type,
        coding: VersionedFileCoding = VersionedFileCoding.readable.dates(.iso8601),
        inElementFolder: Bool = false
    ) -> VersionedFile<Content> {
        VersionedFile(
            url: url,
            versions: versions,
            stamp: .implied,
            mode: 0o600,
            coding: coding,
            inElementFolder: inElementFolder
        )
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
