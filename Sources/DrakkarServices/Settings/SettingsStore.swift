import DrakkarCore
import Foundation
import os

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
    private static let log = Logger(subsystem: "dev.drakkar", category: "settings")

    /// Name of the settings file in the Application Support folder.
    package static let fileName = "settings.json"

    private let file: URL
    private var current: Settings?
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
        current = settings
        for listener in listeners.values {
            listener.yield(settings)
        }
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
    private func readFile() -> Settings {
        do {
            guard let data = try JSONFile.read(file) else { return Settings() }
            return try JSONDecoder().decode(Settings.self, from: data)
        } catch {
            // The broken file stays until the next save, so it can still be fixed by hand.
            Self.log.error(
                "Unreadable settings at \(self.file.path(percentEncoded: false), privacy: .private), using defaults: \(ErrorKind.of(error), privacy: .public) \(error, privacy: .private)"
            )
            return Settings()
        }
    }
}
