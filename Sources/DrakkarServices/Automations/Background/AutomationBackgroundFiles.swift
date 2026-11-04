import DrakkarCore
import Foundation

/// When automations run by their schedule: the setting at the head of Settings › Automations.
package enum AutomationRunMode: String, Sendable, Hashable, Codable, CaseIterable {
    /// Also with Drakkar closed, through launchd.
    case always
    /// Only while Drakkar runs: the app starts the background program every minute.
    case whileOpen = "while_open"
    /// Never by a schedule; `Run now` still works.
    case off

    /// The name the interface gives it.
    package var title: String {
        switch self {
        case .always: "Always"
        case .whileOpen: "While Drakkar is open"
        case .off: "Off"
        }
    }
}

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
}
