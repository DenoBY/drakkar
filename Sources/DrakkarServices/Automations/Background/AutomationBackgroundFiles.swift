import DrakkarModel
import Foundation

/// What `automation-mode.json` holds, written only by the app.
struct AutomationModeContents: Codable, Sendable {
    var version = 1
    var mode = AutomationRunMode.always
}

/// What `automation-change-notices.json` holds, written only by the background program: the version of each
/// automation a banner already told of, so that one change gives one banner.
struct AutomationChangeNotices: Codable, Sendable {
    var version = 1
    /// The hash told of, by the automation's id in lowercase.
    var hashes: [String: String] = [:]

    subscript(id: UUID) -> String? {
        get { hashes[id.uuidString.lowercased()] }
        set { hashes[id.uuidString.lowercased()] = newValue }
    }
}

extension AutomationPlaces {
    /// The versions the app told of itself: the program's file has one writer, and it writes while the app is open
    /// without telling anybody.
    var appChangeNotices: AutomationStateFile<AutomationChangeNotices> {
        AutomationStateFile(url: folder.file("automation-app-change-notices.json"), empty: AutomationChangeNotices())
    }

    var mode: AutomationStateFile<AutomationModeContents> {
        AutomationStateFile(url: folder.file("automation-mode.json"), empty: AutomationModeContents())
    }

    var changeNotices: AutomationStateFile<AutomationChangeNotices> {
        AutomationStateFile(url: folder.file("automation-change-notices.json"), empty: AutomationChangeNotices())
    }

    /// The file the one background program holds its lock on.
    var backgroundLock: URL {
        folder.file("automations-background.lock")
    }

    /// The mark that the failures a good run had already made stale went to Archive once, for every automation.
    var staleFailuresSwept: URL {
        folder.file("inbox-stale-failures-swept")
    }

    /// `automation-requests/`, where anything with a shell can write.
    var requests: URL {
        folder.url.appending(path: "automation-requests", directoryHint: .isDirectory)
    }

    /// `automation-runs/<automation>/<run>/`.
    var runs: URL {
        folder.url.appending(path: "automation-runs", directoryHint: .isDirectory)
    }

    /// `inbox/<item>.json`.
    var inbox: URL {
        folder.url.appending(path: "inbox", directoryHint: .isDirectory)
    }

    /// What a run needs only while it lives, outside every automation's folder: it can hold secrets.
    var runFiles: URL {
        folder.url.appending(path: "automation-run-files", directoryHint: .isDirectory)
    }

    /// The files of one run in ``runFiles``.
    func runFiles(of run: UUID) -> URL {
        runFiles.appending(path: run.uuidString.lowercased(), directoryHint: .isDirectory)
    }

    /// Where SSH connections keep their host keys and, for the length of one call, their private key.
    var ssh: URL {
        folder.url.appending(path: "ssh", directoryHint: .isDirectory)
    }
}

/// The mode file: the app writes it, the background program reads it afresh at every use.
package struct AutomationModeStore: Sendable {
    private let file: AutomationStateFile<AutomationModeContents>

    /// Takes the file in `folder`.
    package init(folder: AppSupportFolder) {
        file = AutomationPlaces(folder: folder).mode
    }

    /// The mode; a missing or unreadable file gives the default.
    package func read() -> AutomationRunMode {
        file.read().mode
    }

    /// Saves the mode the user chose.
    ///
    /// - Throws: `PersistenceError.writeFailed`.
    package func write(_ mode: AutomationRunMode) throws(PersistenceError) {
        try file.update { $0.mode = mode }
    }
}

/// Which version of each automation the user was already told changed.
///
/// The program writes its own file and banners only while the app is closed; the app writes its own and tells while
/// it is open.
package struct AutomationChangeLog: Sendable {
    private let program: AutomationStateFile<AutomationChangeNotices>
    private let app: AutomationStateFile<AutomationChangeNotices>

    /// Takes the files in `folder`.
    package init(folder: AppSupportFolder) {
        let places = AutomationPlaces(folder: folder)
        program = places.changeNotices
        app = places.appChangeNotices
    }

    /// Whether the app told of `hash` of the automation.
    package func toldByApp(_ id: UUID, hash: String) -> Bool {
        app.read()[id] == hash
    }

    /// Whether the program, which banners only while the app is closed, took note of `hash` of the automation.
    package func toldByProgram(_ id: UUID, hash: String) -> Bool {
        program.read()[id] == hash
    }

    /// Notes that the app told of `hash` of the automation.
    ///
    /// - Throws: `PersistenceError.writeFailed`.
    package func noteToldByApp(_ id: UUID, hash: String) throws(PersistenceError) {
        try app.update { $0[id] = hash }
    }
}

/// The lock that keeps one background program per data folder.
///
/// launchd starts no second copy while the first lives, but the app starts the subcommand too. The `flock` goes
/// with the process however it ends, so a crashed copy leaves nothing held.
package final class AutomationBackgroundLock: Sendable {
    private let descriptor: Int32

    private init(descriptor: Int32) {
        self.descriptor = descriptor
    }

    deinit {
        // Unlocked before the close: a process being started shares the descriptor until its exec.
        flock(descriptor, LOCK_UN)
        close(descriptor)
    }

    /// Takes the lock of `folder`, creating the folder when needed.
    ///
    /// - Returns: The lock, held while it lives; `nil` when another copy holds it.
    /// - Throws: `InstanceError.lockFailed` when the file cannot be opened.
    package static func claim(_ folder: AppSupportFolder) throws(InstanceError) -> AutomationBackgroundLock? {
        let path = AutomationPlaces(folder: folder).backgroundLock.path(percentEncoded: false)
        do {
            try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
        } catch {
            throw .lockFailed(path: path, reason: error.localizedDescription)
        }
        // Close-on-exec: an agent or a script started by this copy must not keep the folder held after it is gone.
        let descriptor = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw .lockFailed(path: path, reason: InstanceLock.lastError()) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            let code = errno
            close(descriptor)
            guard code == EWOULDBLOCK else { throw .lockFailed(path: path, reason: String(cString: strerror(code))) }
            return nil
        }
        return AutomationBackgroundLock(descriptor: descriptor)
    }

    /// Returns whether a copy lives on `folder`, for whoever only needs to know: a record left `running` by a copy
    /// that crashed says nothing once no copy lives.
    ///
    /// A copy that starts in the very moment of this read leaves at once, and the next wake starts another.
    package static func isHeld(_ folder: AppSupportFolder) -> Bool {
        let path = AutomationPlaces(folder: folder).backgroundLock.path(percentEncoded: false)
        let descriptor = open(path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_SH | LOCK_NB) == 0 else { return errno == EWOULDBLOCK }
        flock(descriptor, LOCK_UN)
        return false
    }
}
