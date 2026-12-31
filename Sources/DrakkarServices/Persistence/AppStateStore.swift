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
package actor FileAppStateStore: AppStateStore {
    package static let fileName = "state.json"

    private let url: URL
    /// The file on disk is one this run must not replace: unreadable, of another version, or still the only copy of
    /// what another file has not taken from it.
    private var keepsFile: Bool
    private static let log = DrakkarLog(.app)

    /// Creates a store on `file`.
    ///
    /// - Parameters:
    ///   - file: The file.
    ///   - keepsFile: True to leave the file as it is this run, for a file that is still the only copy of what
    ///     another file has not taken from it yet.
    package init(file: URL, keepsFile: Bool = false) {
        url = file
        self.keepsFile = keepsFile
    }

    /// Creates a store on `state.json` in `folder`.
    package init(folder: AppSupportFolder, keepsFile: Bool = false) {
        self.init(file: folder.file(Self.fileName), keepsFile: keepsFile)
    }

    private var file: VersionedFile<AppState> {
        Self.file(at: url)
    }

    static func file(at url: URL) -> VersionedFile<AppState> {
        VersionedFile(url: url, versions: Versions.self, coding: .readable.dates(.iso8601Milliseconds))
    }

    /// 4 gave each project its `id` and its `places` on servers, and a Scratch session its `machine`; 5 left the
    /// projects' preferences and the workspaces of several repositories to files of this Mac's host; 6 made Review a
    /// panel of Workspaces and its file a tab, beside the tabs of commits' files; 7 gave the Scratch window tabs.
    private enum Versions: Int, DataFileVersions {
        case v4 = 4
        case v5 = 5
        case v6 = 6
        case v7 = 7
        case v8 = 8

        static let kind = DataFileKind.userData

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v4:
                guard case .object(var state) = file else { return file }
                state["projectPreferences"] = nil
                state["workspaceGroups"] = nil
                return .object(state)
            case .v5:
                return ReviewModeStep.upgraded(file)
            case .v6:
                return ScratchTabsStep.upgraded(file)
            case .v7:
                return ISODatesStep.upgraded(file)
            case .v8:
                return nil
            }
        }
    }

    /// Writes a `state.json` that holds `state` into `folder` before any store runs on it, for a harness that lays
    /// out a data folder.
    package static func write(_ state: AppState, in folder: AppSupportFolder) throws(VersionedFileError) {
        try file(at: folder.file(fileName)).write(state)
    }

    package func load() throws(PersistenceError) -> AppState? {
        let path = file.url.path(percentEncoded: false)
        switch file.read() {
        case .missing:
            return nil
        case .content(let state, _):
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
            throw .invalidData(path: path, reason: ErrorText.of(error))
        }
    }

    package func save(_ state: AppState) throws(PersistenceError) {
        guard !keepsFile else { return }
        do throws(VersionedFileError) {
            try file.write(state)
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
