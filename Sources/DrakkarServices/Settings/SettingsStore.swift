import DrakkarCore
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

    private let file: URL
    private var current: Settings?
    /// The file on disk is one this run must not replace: it could not be read, or moved aside.
    private var keepsFile = false
    private var listeners: [UUID: AsyncStream<Settings>.Continuation] = [:]

    /// Creates a store on `file`; nothing is read until the first `load()`.
    package init(file: URL) {
        self.file = file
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
        try JSONFile.write(JSONFile.encode(settings, for: file), to: file)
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

    /// The saved settings; defaults when the file is missing or unreadable.
    ///
    /// A file that is not settings JSON moves to `settings.broken.json`, so the next save does not
    /// erase what may still be fixed by hand; one that cannot be read, or moved, stays, and this run
    /// saves nothing over it.
    private func readFile() -> Settings {
        let data: Data
        do {
            guard let read = try JSONFile.read(file) else { return Settings() }
            data = read
        } catch {
            keepsFile = FileManager.default.fileExists(atPath: file.path(percentEncoded: false))
            Self.log.error(
                "Unreadable settings, using defaults",
                error: error,
                context: self.file.path(percentEncoded: false)
            )
            return Settings()
        }
        do {
            return try JSONDecoder().decode(Settings.self, from: data)
        } catch {
            let broken = JSONFile.setAside(file)
            keepsFile = broken == nil
            Self.log.error(
                "Broken settings moved aside, using defaults",
                error: error,
                context:
                    "\(self.file.path(percentEncoded: false)) moved to \(broken?.path(percentEncoded: false) ?? "nowhere")"
            )
            return Settings()
        }
    }
}
