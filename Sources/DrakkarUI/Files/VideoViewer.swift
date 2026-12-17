import AVFoundation
import AVKit
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState

/// The video player of Files: the system player, its controls floating over the picture, fitted into the view with
/// the picture viewer's margin; or words in the middle when the video does not play.
///
/// A video opens paused on its first frame and never plays by itself: it pauses as its tab goes behind another, its
/// window is minimized or closed. A video changed on disk loads again, paused where it was when the new one is long
/// enough. No zoom: the picture always fits, and the player's button shows it full screen.
final class VideoViewer: FlippedView {
    /// Where the player reads the video from.
    enum Source {
        /// A video on this Mac: the player reads the file itself, in pieces, however large.
        case file(URL)
        /// The bytes of a video on a server, played from a copy in the temporary folder.
        case bytes(Data)
    }

    /// What the viewer shows.
    private enum Shown: Equatable {
        /// A read of a video, numbered by ``EditorDocument/videoVersion``.
        case video(version: Int)
        /// The words for a format macOS does not play.
        case unplayable(name: String)
    }

    /// Runs with what the player found in the video, its size and duration, and with `nil` when it plays none.
    var onFacts: ((VideoFacts?) -> Void)?

    private let player = AVPlayer()
    private let playerView = AVPlayerView()
    private let words = ViewerWords()
    private var shown: Shown?
    /// The picture's size as played; `nil` until the video is loaded, or for one without a picture.
    private var pictureSize: CGSize?
    private var loading: Task<Void, Never>?
    /// Writes the copies of servers' videos the player plays.
    private let copies: any VideoCopies
    /// The copy of a server's video the player plays; `nil` for a video on this Mac.
    private var copy: (any VideoCopy)?
    private var statusWatch: NSKeyValueObservation?
    /// The place in the video to go back to once its new version is ready to play.
    private var resumeAt: CMTime?

    /// Creates the player; `copies` writes what it plays of a server's video.
    init(copies: any VideoCopies) {
        self.copies = copies
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = Theme.Color.surfaceTerminal.nsColor.cgColor
        playerView.player = player
        playerView.controlsStyle = .floating
        playerView.allowsPictureInPicturePlayback = false
        playerView.showsFullScreenToggleButton = true
        playerView.isHidden = true
        words.isHidden = true
        [playerView, words].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Takes the keyboard until the video is loaded, then hands it to the player.
    override var acceptsFirstResponder: Bool { true }

    /// The view that takes the keyboard when the tab is shown: the player, where Space plays and pauses and the
    /// arrows step; the viewer while the video loads, the player hidden until then.
    var keyView: NSView {
        playerView.isHidden ? self : playerView
    }

    // MARK: - Showing

    /// Loads a read of the video, paused; the same read again loads nothing.
    ///
    /// A new read of a video already shown keeps its place when the new one is long enough.
    ///
    /// - Parameters:
    ///   - source: The file on this Mac or the bytes from a server.
    ///   - version: The read, ``EditorDocument/videoVersion``.
    ///   - name: The file name, for the copy and the words.
    func show(_ source: Source, version: Int, name: String) {
        guard shown != .video(version: version) else { return }
        let place = player.currentItem == nil ? nil : player.currentTime()
        shown = .video(version: version)
        player.pause()
        loading?.cancel()
        loading = Task { [weak self] in
            await self?.load(source, version: version, name: name, keeping: place)
        }
    }

    /// Shows that macOS does not play the video's format.
    func showUnplayable(name: String) {
        guard shown != .unplayable(name: name) else { return }
        shown = .unplayable(name: name)
        show(problem: .format, name: name)
    }

    /// Pauses the video.
    func pause() {
        player.pause()
    }

    /// Stops the player and removes the copy of a server's video, as the tab closes.
    func close() {
        loading?.cancel()
        shown = nil
        stop()
    }

    private func load(_ source: Source, version: Int, name: String, keeping place: CMTime?) async {
        let url: URL
        var newCopy: (any VideoCopy)?
        switch source {
        case .file(let file):
            url = file
        case .bytes(let data):
            do {
                let made = try await copies.copy(data, name: name)
                newCopy = made
                url = made.url
            } catch {
                // Re-check after await: another read or the tab's close came meanwhile.
                guard isCurrent(version) else { return }
                show(problem: .broken(reason: ErrorText.of(error)), name: name)
                return
            }
        }
        guard isCurrent(version) else { return }
        let asset = AVURLAsset(url: url)
        let found: FoundVideo
        do {
            found = try await FoundVideo.load(asset)
        } catch {
            guard isCurrent(version) else { return }
            show(problem: .broken(reason: Self.reason(of: error)), name: name)
            return
        }
        // Re-check after await: another read or the tab's close came meanwhile.
        guard isCurrent(version) else { return }
        guard found.isPlayable else {
            show(problem: .broken(reason: nil), name: name)
            return
        }
        putInPlayer(AVPlayerItem(asset: asset), found: found, place: place)
        // The old copy goes once the player let go of it.
        copy = newCopy
    }

    private func isCurrent(_ version: Int) -> Bool {
        !Task.isCancelled && shown == .video(version: version)
    }

    /// Puts a loaded video in the player, paused at its first frame or at `place` when the video is that long.
    private func putInPlayer(_ item: AVPlayerItem, found: FoundVideo, place: CMTime?) {
        let id = ObjectIdentifier(item)
        statusWatch = item.observe(\.status, options: [.initial, .new]) { [weak self] _, _ in
            // AVFoundation does not say on which thread it reports the status.
            Task { @MainActor [weak self] in self?.statusChanged(of: id) }
        }
        resumeAt = place.flatMap { $0 < found.duration ? $0 : nil }
        player.pause()
        player.replaceCurrentItem(with: item)
        pictureSize = found.size
        words.isHidden = true
        let hadKeyboard = window?.firstResponder === self
        playerView.isHidden = false
        if hadKeyboard { window?.makeFirstResponder(playerView) }
        needsLayout = true
        onFacts?(found.facts)
    }

    private func statusChanged(of id: ObjectIdentifier) {
        guard let item = player.currentItem, ObjectIdentifier(item) == id else { return }
        switch item.status {
        case .readyToPlay:
            guard let place = resumeAt else { return }
            resumeAt = nil
            player.seek(to: place, toleranceBefore: .zero, toleranceAfter: .zero)
        case .failed:
            guard case .video = shown else { return }
            show(problem: .broken(reason: item.error.map(Self.reason(of:))), name: nameOfShown)
        case .unknown:
            break
        @unknown default:
            break
        }
    }

    /// The file name the words name: the copy's, or the last part of the file the player reads.
    private var nameOfShown: String {
        ((player.currentItem?.asset as? AVURLAsset)?.url.lastPathComponent) ?? ""
    }

    /// Shows why the video does not play, in the middle, the reason under it.
    private func show(problem: UnplayableVideo, name: String) {
        stop()
        words.show(problem.sentence(name: name), detail: problem.detail)
        words.isHidden = false
    }

    /// Empties the player and forgets the video and its copy.
    private func stop() {
        player.pause()
        statusWatch = nil
        resumeAt = nil
        player.replaceCurrentItem(with: nil)
        copy = nil
        pictureSize = nil
        // The keyboard stays in the viewer for the next video, not in the window.
        if let responder = window?.firstResponder as? NSView, responder.isDescendant(of: playerView) {
            window?.makeFirstResponder(self)
        }
        playerView.isHidden = true
        words.isHidden = true
        needsLayout = true
        onFacts?(nil)
    }

    /// Returns AVFoundation's reason a video does not open, as it gives it for a damaged file.
    private static func reason(of error: any Error) -> String {
        let error = error as NSError
        return error.localizedFailureReason ?? ErrorText.of(error)
    }

    // MARK: - Pausing

    override func viewDidHide() {
        super.viewDidHide()
        player.pause()
    }

    /// What the window does that pauses the video.
    private static let windowLeaves = [NSWindow.didMiniaturizeNotification, NSWindow.willCloseNotification]

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        guard let window, newWindow !== window else { return }
        for name in Self.windowLeaves {
            NotificationCenter.default.removeObserver(self, name: name, object: window)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else {
            player.pause()
            return
        }
        for name in Self.windowLeaves {
            NotificationCenter.default.addObserver(self, selector: #selector(windowLeft), name: name, object: window)
        }
    }

    @objc private func windowLeft() {
        player.pause()
    }

    // MARK: - Layout

    override func layout() {
        super.layout()
        words.frame = bounds
        // Full screen takes the player into a window of its own.
        guard playerView.superview === self else { return }
        playerView.frame = VideoFrame.fitted(pictureSize ?? .zero, in: bounds, margin: FilesMetrics.viewerMargin)
    }
}

/// What loading a video found in it.
private struct FoundVideo {
    var isPlayable: Bool
    var duration: CMTime
    /// The picture's size as played; `nil` for a video without a picture.
    var size: CGSize?

    /// The size and duration for the status bar; `nil` without a picture.
    var facts: VideoFacts? {
        guard let size, duration.isNumeric else { return nil }
        let seconds = max(0, duration.seconds)
        return VideoFacts(width: Int(size.width), height: Int(size.height), duration: .seconds(seconds))
    }

    /// Loads what the player needs to know before it plays the video.
    ///
    /// - Throws: AVFoundation's error for a file it cannot read as a video.
    static func load(_ asset: AVURLAsset) async throws -> FoundVideo {
        let (isPlayable, duration) = try await asset.load(.isPlayable, .duration)
        var size: CGSize?
        if let track = try await asset.loadTracks(withMediaType: .video).first {
            let (natural, transform) = try await track.load(.naturalSize, .preferredTransform)
            size = VideoFrame.shownSize(natural: natural, transform: transform)
        }
        return FoundVideo(isPlayable: isPlayable, duration: duration, size: size)
    }
}
