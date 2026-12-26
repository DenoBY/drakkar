import DrakkarCore
import DrakkarLocalFiles
import DrakkarModel
import Foundation

/// Loads and saves the user's settings and tells listeners when they change.
package protocol SettingsStore: Sendable {
    /// Returns the current settings; defaults when nothing was saved yet.
    func load() async -> Settings

    /// Saves `settings` and sends them to every change stream.
    ///
    /// - Throws: `PersistenceError.writeFailed` when the file cannot be written. Listeners still
    ///   get the new settings: the app keeps using them for this run.
    func save(_ settings: Settings) async throws(PersistenceError)

    /// Streams the settings every time they are saved, starting with the current ones.
    ///
    /// The stream ends when the iteration ends.
    func changes() async -> AsyncStream<Settings>
}

/// `SettingsStore` on a JSON file, by default `~/Library/Application Support/Drakkar/settings.json`.
package actor FileSettingsStore: SettingsStore {
    private static let log = DrakkarLog(.storage)

    /// Name of the settings file in the Application Support folder.
    package static let fileName = "settings.json"

    private let url: URL
    private var current: Settings?
    /// The file on disk is one this run must not replace: it could not be read, or moved aside.
    private var keepsFile = false
    private var listeners: [UUID: AsyncStream<Settings>.Continuation] = [:]

    /// Creates a store on `file`; nothing is read until the first `load()`.
    package init(file: URL) {
        url = file
    }

    /// Version 2, which gave each agent of Scratch a permission mode of its own; 1 the file does not state.
    ///
    /// A new setting is a new key without a new version, and a key this version does not know is not written back.
    nonisolated var file: VersionedFile<JSONValue> {
        VersionedFile(url: url, versions: Versions.self, stamp: .implied)
    }

    private enum Versions: Int, DataFileVersions {
        case v1 = 1
        case v2 = 2

        static let kind = DataFileKind.userData

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1: ScratchModesStep.upgraded(file)
            case .v2: nil
            }
        }
    }

    /// Creates a store on `settings.json` in `folder`.
    package init(folder: AppSupportFolder) {
        self.init(file: folder.file(Self.fileName))
    }

    package func load() -> Settings {
        if let current {
            return current
        }
        let settings = readFile()
        current = settings
        return settings
    }

    package func save(_ settings: Settings) throws(PersistenceError) {
        _ = load()
        current = settings
        for listener in listeners.values {
            listener.yield(settings)
        }
        guard !keepsFile else { return }
        let path = file.url.path(percentEncoded: false)
        let content: JSONValue
        do {
            content = try JSONValue(encoding: settings)
        } catch {
            throw .writeFailed(path: path, reason: ErrorText.of(error))
        }
        do throws(VersionedFileError) {
            try file.write(content)
        } catch {
            throw PersistenceError(writing: file.url, error)
        }
    }

    package func changes() -> AsyncStream<Settings> {
        let (stream, continuation) = AsyncStream.makeStream(of: Settings.self, bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        listeners[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeListener(id) }
        }
        continuation.yield(load())
        return stream
    }

    private func removeListener(_ id: UUID) {
        listeners[id] = nil
    }

    /// The saved settings file; defaults when it is missing or unreadable.
    ///
    /// A file that is not settings JSON moves to `settings.broken.json`, so the next save does not
    /// erase what may still be fixed by hand; one that cannot be read, or moved, stays, and so does one of a version
    /// this Drakkar does not read, and this run saves nothing over it.
    private func readFile() -> Settings {
        let path = file.url.path(percentEncoded: false)
        let found = file.read()
        let failure: any Error
        switch found {
        case .missing:
            return Settings()
        case .content(let json, _):
            do {
                return try json.decode(Settings.self)
            } catch {
                failure = error
            }
        case .newer(let version), .older(let version):
            keepsFile = true
            Self.log.error("Settings of another version, using defaults", detail: "\(path): \(version)")
            return Settings()
        case .unreadable(let reason):
            keepsFile = FileManager.default.fileExists(atPath: path)
            Self.log.error("Unreadable settings, using defaults", detail: "\(path): \(reason)")
            return Settings()
        case .broken(let error):
            failure = error
        }
        let broken = file.setAside()
        keepsFile = broken == nil
        Self.log.error(
            "Broken settings moved aside, using defaults",
            error: failure,
            context: "\(path) moved to \(broken?.path(percentEncoded: false) ?? "nowhere")"
        )
        return Settings()
    }
}
