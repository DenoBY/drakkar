import AppKit
import DrakkarCore

/// Plays the sounds of notifications: a macOS sound by name or a file of the user's.
package final class NotificationSoundPlayer {
    /// The sound playing now: a file's sound must outlive the call, and the next sound cuts it off.
    private var playing: NSSound?

    package init() {}

    /// Plays `sound` once, stopping the one before; `none` and a file that cannot be read play nothing.
    package func play(_ sound: NotificationSound) {
        playing?.stop()
        playing = NSSound.player(of: sound)
        playing?.play()
    }
}

extension NSSound {
    /// The player of `sound`; `nil` for `none` and for a file that cannot be read.
    nonisolated static func player(of sound: NotificationSound) -> NSSound? {
        switch sound {
        case .none: nil
        case .system(let name): NSSound(named: name)
        case .file(let path): NSSound(contentsOf: URL(filePath: path), byReference: true)
        }
    }
}
