import DrakkarCore
import Foundation

/// Recent crashes of each language server, for the restart after a crash as vscode-languageclient
/// does it (`Editor.dc.html`, "перезапуск после падения"): the pause doubles from the first crash,
/// and the fifth crash within three minutes ends the attempts.
struct ServerCrashes {
    /// How long a crash counts.
    static let window: Duration = .seconds(180)
    /// Crashes within ``window`` that end the attempts.
    static let limit = 5

    private var times: [LanguageServerKey: [ContinuousClock.Instant]] = [:]

    /// Records a crash of the server `key` at `now`.
    ///
    /// - Parameters:
    ///   - key: The server that crashed.
    ///   - now: When it crashed.
    ///   - firstPause: The pause after the first crash; each later one in the window doubles it.
    /// - Returns: How long to wait before starting it again; `nil` once it crashed ``limit`` times
    ///   within ``window``.
    mutating func record(_ key: LanguageServerKey, at now: ContinuousClock.Instant, firstPause: Duration) -> Duration? {
        var recent = (times[key] ?? []).filter { now - $0 < Self.window }
        recent.append(now)
        times[key] = recent
        guard recent.count < Self.limit else { return nil }
        return firstPause * (1 << (recent.count - 1))
    }

    /// Forgets the crashes of `key`, as when the user starts it again.
    mutating func reset(_ key: LanguageServerKey) {
        times[key] = nil
    }
}
