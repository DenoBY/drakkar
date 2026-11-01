import AppKit
import DrakkarCore

/// Plays the sounds of notifications: a macOS sound by name or a file of the user's.
final class NotificationSoundPlayer {
    /// The sound playing now: a file's sound must outlive the call, and the next sound cuts it off.
    private var playing: NSSound?

    /// Plays `sound` once, stopping the one before; `none` and a file that cannot be read play nothing.
    func play(_ sound: NotificationSound) {
        playing?.stop()
        playing =
            switch sound {
            case .none: nil
            case .system(let name): NSSound(named: name)
            case .file(let path): NSSound(contentsOf: URL(filePath: path), byReference: true)
            }
        playing?.play()
    }
}
