import DrakkarLocalFiles
import DrakkarModel
import Foundation

/// Keeps the state Drakkar restores on the next launch.
package protocol AppStateStore: Sendable {
    /// Reads the saved state.
    ///
    /// A broken file is moved aside before the error is thrown, so the next save does not erase
    /// what may still be fixed by hand. A file that cannot be read, or is a newer Drakkar's, stays
    /// where it is and turns saving off for this run; one older than this Drakkar reads is set aside.
    ///
    /// - Returns: The state, or `nil` when nothing was saved yet.
    /// - Throws: `PersistenceError` when the file cannot be read, is broken, or is of another version.
    func load() async throws(PersistenceError) -> AppState?

    /// Replaces the saved state; does nothing while ``load()`` left a file in place that this
    /// Drakkar must not replace.
    ///
    /// - Throws: `PersistenceError.writeFailed`.
    func save(_ state: AppState) async throws(PersistenceError)
}

/// `AppStateStore` on a versioned JSON file, by default `~/Library/Application Support/Drakkar/state.json`, and its
/// one writer.
///
/// The file holds the window's ``AppState`` and, beside it in the same object, ``ThisMacHostState``: the projects'
/// preferences and the workspaces of several repositories, which this Mac's host keeps through ``loadPreferences()``
/// and ``savePreferences(_:)``, ``loadGroups()`` and ``saveGroups(_:)``. Each side saves only its own part, and the
/// store writes it beside what the other last had, so neither can write over the other's.
package actor FileAppStateStore: AppStateStore {
    private let url: URL
    /// The file on disk is one this run must not replace: unreadable, or of another version.
    private var keepsFile = false
    /// What the file holds, as last read or written; `nil` before it is read.
    private var known: StateFile?
    /// Why the read the host made for the preferences failed: the next ``load()`` reports it, as the file it
    /// read may be set aside since.
    private var failure: PersistenceError?
    private static let log = DrakkarLog(.app)

    /// Creates a store on `file`.
    package init(file: URL) {
        url = file
    }

    /// Creates a store on `state.json` in `folder`.
    package init(folder: AppSupportFolder) {
        self.init(file: folder.file("state.json"))
    }

    private var file: VersionedFile<StateFile> {
        Self.file(at: url)
    }

    static func file(at url: URL) -> VersionedFile<StateFile> {
        VersionedFile(url: url, versions: Versions.self)
    }

    /// 4 gave each project its `id` and its `places` on servers, and a Scratch session its `machine`.
    private enum Versions: Int, DataFileVersions {
        case v4 = 4

        static let kind = DataFileKind.userData

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v4: nil
            }
        }
    }

    /// Writes a `state.json` that holds `state` and `host` into `folder` before any store runs on it, for a harness
    /// that lays out a data folder.
    package static func write(
        _ state: AppState,
        host: ThisMacHostState = ThisMacHostState(),
        in folder: AppSupportFolder
    ) throws(VersionedFileError) {
        try file(at: folder.file("state.json")).write(StateFile(window: state, host: host))
    }

    package func load() throws(PersistenceError) -> AppState? {
        if let failure {
            self.failure = nil
            throw failure
        }
        return try read()?.window
    }

    private func read() throws(PersistenceError) -> StateFile? {
        let path = file.url.path(percentEncoded: false)
        switch file.read() {
        case .missing:
            return nil
        case .content(let state, _):
            known = state
            return state
        case .unreadable(let reason):
            keepsFile = true
            throw .readFailed(path: path, reason: reason)
        // A newer layout could hold what this version does not know, and the next save would erase it.
        case .newer(let version):
            keepsFile = true
            throw .unsupportedVersion(path: path, version: version)
        case .older(let version):
            keepsFile = true
            Self.log.error("state.json of version \(version) is older than this Drakkar reads and was not set aside")
            throw .unsupportedVersion(path: path, version: version)
        case .broken(let error):
            if file.setAside() == nil { keepsFile = true }
            throw .invalidData(path: path, reason: error.localizedDescription)
        }
    }

    /// Replaces the window's part of the file; the host's stays as the host last wrote it.
    package func save(_ state: AppState) throws(PersistenceError) {
        try write(StateFile(window: state, host: known?.host ?? ThisMacHostState()))
    }

    /// Reads the workspaces of several repositories the file holds, for this Mac's host.
    ///
    /// - Returns: The records; empty when the file has none or cannot be read.
    package func loadGroups() -> [WorkspaceGroup] {
        readForHost()
        return known?.host.workspaceGroups ?? []
    }

    /// Replaces the workspaces of several repositories in the file, the rest as it was, for this Mac's host; does
    /// nothing while the file is one this Drakkar must not replace.
    ///
    /// - Throws: `PersistenceError.writeFailed`.
    package func saveGroups(_ groups: [WorkspaceGroup]) throws(PersistenceError) {
        try changeHost { $0.workspaceGroups = groups }
    }

    /// Reads the projects' preferences the file holds, for this Mac's host.
    ///
    /// - Returns: The entries; empty when the file has none or cannot be read.
    package func loadPreferences() -> [ProjectPreferences] {
        readForHost()
        return known?.host.projectPreferences ?? []
    }

    /// Replaces the projects' preferences in the file, the rest as it was, for this Mac's host; does nothing
    /// while the file is one this Drakkar must not replace.
    ///
    /// - Throws: `PersistenceError.writeFailed`.
    package func savePreferences(_ entries: [ProjectPreferences]) throws(PersistenceError) {
        try changeHost { $0.projectPreferences = entries }
    }

    /// Writes the host's part changed by `change`; the window's stays as the window last saved it.
    private func changeHost(_ change: (inout ThisMacHostState) -> Void) throws(PersistenceError) {
        readForHost()
        var host = known?.host ?? ThisMacHostState()
        change(&host)
        try write(StateFile(window: known?.window ?? AppState(), host: host))
    }

    /// Reads the file once for the host, before the app does: a failure is logged and kept for the app's
    /// ``load()``.
    private func readForHost() {
        guard known == nil, failure == nil else { return }
        do {
            _ = try read()
        } catch {
            Self.log.error("Reading the app state failed", error: error)
            failure = error
        }
    }

    private func write(_ state: StateFile) throws(PersistenceError) {
        guard !keepsFile else { return }
        do throws(VersionedFileError) {
            try file.write(state)
            known = state
        } catch {
            let path = file.url.path(percentEncoded: false)
            switch error {
            case .newer(let version), .older(let version):
                keepsFile = true
                throw .unsupportedVersion(path: path, version: version)
            case .readFailed(let reason), .encodeFailed(let reason), .writeFailed(let reason):
                throw .writeFailed(path: path, reason: reason)
            }
        }
    }
}

/// `state.json` in memory: the window's part and the host's, each with its own keys of one object.
struct StateFile: Sendable, Codable {
    var window: AppState
    var host: ThisMacHostState

    init(window: AppState, host: ThisMacHostState) {
        self.window = window
        self.host = host
    }

    init(from decoder: any Decoder) throws {
        window = try AppState(from: decoder)
        host = try ThisMacHostState(from: decoder)
    }

    func encode(to encoder: any Encoder) throws {
        try window.encode(to: encoder)
        try host.encode(to: encoder)
    }
}
