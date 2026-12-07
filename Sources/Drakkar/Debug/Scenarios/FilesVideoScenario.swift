#if DEBUG
import AVFoundation
import AVKit
import AppKit
import CoreVideo
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// A video in Files: an MP4 opens in the system player paused on its first frame, its size, duration, type and bytes
/// in the status bar; Space plays it; another tab pauses it, and it is still paused where it was on coming back; a
/// WebM says macOS does not play it.
enum FilesVideoScenario {
    static let clip = "media/clip.mp4"
    static let webm = "media/clip.webm"
    static let readme = "README.md"
    static let width = 320
    static let height = 180
    /// Long enough not to end by itself while the scenario plays it.
    static let seconds = 10
    static let framesPerSecond: Int32 = 5
    /// Not a WebM a player could read, and over a kilobyte, so the bar says kB.
    static let webmBytes = Data(String(repeating: "webm ", count: 620).utf8)

    static let scenario = Scenario(
        block: .files,
        covers: ScenarioPaths(
            "Sources/DrakkarCore/Files/ViewerKind.swift",
            "Sources/DrakkarCore/Files/UnplayableVideo.swift",
            "Sources/DrakkarState/Files/FilesStore+Viewers.swift",
            "Sources/DrakkarState/Files/EditorDocument.swift",
            "Sources/DrakkarUI/Files/VideoViewer.swift",
            "Sources/DrakkarUI/Files/VideoFrame.swift",
            "Sources/DrakkarUI/Files/VideoCopy.swift",
            "Sources/DrakkarUI/Files/ViewerWords.swift",
            "Sources/DrakkarUI/Files/FilesStatusBar.swift",
            "Sources/DrakkarUI/Files/FilesStatusFit.swift",
            "Sources/DrakkarUI/Files/FilesWorkArea.swift",
        ),
        summary:
            "Files video: an MP4 paused on its first frame with its size and duration in the bar, Space plays, "
            + "another tab pauses it, a WebM can't be played"
    ) { s in
        var clipBytes = 0
        let repo = try await s.prepare("Make shop with \(clip) of \(seconds) s, \(webm) and \(readme)") {
            let repo = try await s.disk.makeGitRepository("shop")
            let media = repo.appending(path: "media", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
            let movie = repo.appending(path: clip)
            try await writeMovie(to: movie)
            clipBytes = try Data(contentsOf: movie).count
            try webmBytes.write(to: repo.appending(path: webm))
            try await s.disk.commit("Add the media", writing: [readme: "# Shop\n"], in: repo)
            return repo
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        let mode = try s.ui.files(of: project)

        try await s.step("Press ⇧⌘E (Files)") {
            try s.user.press("e", [.command, .shift], in: window)
        } expect: {
            _ = try s.ui.treeRow("media/", in: window)
        }
        try await s.step("Click media/ in the tree") {
            try s.user.press(try s.ui.treeRow("media/", in: window))
        } expect: {
            _ = try s.ui.treeRow(clip, in: window)
        }

        var player: AVPlayer?
        let info = "\(width) × \(height) · 0:\(seconds) · MP4 · \(UnreadableText.size(clipBytes))"
        try await open(clip, in: window, s: s) {
            let active = try s.found(mode.active, "a file open")
            try ScenarioCheckFailure.requireEqual(active.content, .viewer(.video), "the open file's content")
            let view = try requirePlayerView(in: window, s: s)
            let shown = try s.found(view.player, "the player")
            try ScenarioCheckFailure.requireEqual(shown.currentItem?.status, .readyToPlay, "the video loaded")
            try s.check(shown.rate == 0, "paused", got: "rate \(shown.rate)")
            try s.check(shown.currentTime().seconds == 0, "on the first frame", got: "\(shown.currentTime().seconds) s")
            try s.check(view.allowsPictureInPicturePlayback == false, "no Picture in Picture", got: "allowed")
            try FilesImageViewerScenario.requireStatus(info, in: window, s: s)
            try s.check(hasKeyboard(view, in: window), "the keyboard in the player", got: s.ui.focus(in: window))
            player = shown
        }
        await s.shot("video", of: window)

        try await s.step("Press Space") {
            s.user.pressInFocus(" ", [], in: window)
        } expect: {
            let shown = try s.found(player, "the player")
            try s.check(shown.rate > 0, "playing", got: "rate \(shown.rate)")
            try s.check(
                shown.currentTime().seconds > 0.4,
                "the video going on",
                got: "\(shown.currentTime().seconds) s"
            )
        }

        var pausedAt = 0.0
        try await open(readme, in: window, s: s) {
            let active = try s.found(mode.active, "a file open")
            try ScenarioCheckFailure.requireEqual(active.path, readme, "the open file")
            let shown = try s.found(player, "the player")
            try s.check(shown.rate == 0, "paused behind the tab", got: "rate \(shown.rate)")
            pausedAt = shown.currentTime().seconds
        }

        try await open(clip, in: window, s: s) {
            let active = try s.found(mode.active, "a file open")
            try ScenarioCheckFailure.requireEqual(active.path, clip, "the open file")
            _ = try requirePlayerView(in: window, s: s)
            let shown = try s.found(player, "the player")
            try s.check(shown.rate == 0, "still paused", got: "rate \(shown.rate)")
            try s.check(
                pausedAt > 0 && abs(shown.currentTime().seconds - pausedAt) < 0.01,
                "where it was paused, \(pausedAt) s",
                got: "\(shown.currentTime().seconds) s"
            )
            try FilesImageViewerScenario.requireStatus(info, in: window, s: s)
        }

        try await open(webm, in: window, s: s) {
            _ = try s.ui.label(UnplayableVideo.format.sentence(name: "clip.webm"), in: window)
            _ = try s.ui.label("macOS plays MP4, MOV and M4V", in: window)
            try s.check(
                s.ui.views(in: window).contains { $0 is AVPlayerView } == false,
                "no player",
                got: "one shown"
            )
            try FilesImageViewerScenario.requireStatus(
                "WEBM · \(UnreadableText.size(webmBytes.count))",
                in: window,
                s: s
            )
        }
        await s.shot("webm", of: window)
    }

    // MARK: - Probes

    /// Clicks the row of the file at `path` in the tree and presses Return, as the keyboard goes into the tab.
    private static func open(
        _ path: String,
        in window: NSWindow,
        s: ScenarioContext,
        expect: () async throws -> Void
    ) async throws {
        try await s.step("Click \(path) in the tree") {
            try s.user.press(try s.ui.treeRow(path, in: window))
        } expect: {
            _ = try s.ui.treeRow(path, in: window)
        }
        try await s.step("Press Return to go into \(path)", { s.user.type("\n", in: window) }, expect: expect)
    }

    private static func requirePlayerView(in window: NSWindow, s: ScenarioContext) throws(ScenarioCheckFailure)
        -> AVPlayerView
    {
        try s.found(s.ui.views(in: window).compactMap { $0 as? AVPlayerView }.first, "the player on screen")
    }

    /// True while the keyboard is in the player or a view of its own.
    private static func hasKeyboard(_ view: AVPlayerView, in window: NSWindow) -> Bool {
        guard let responder = window.firstResponder as? NSView else { return false }
        return responder === view || responder.isDescendant(of: view)
    }

    // MARK: - The movie

    /// Writes an H.264 MP4 of ``width`` × ``height``, ``seconds`` long, its colour moving from frame to frame.
    private static func writeMovie(to url: URL) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height,
            ]
        )
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
            ]
        )
        writer.add(input)
        guard writer.startWriting() else {
            throw ScenarioCheckFailure(expected: "the movie written", actual: "\(String(describing: writer.error))")
        }
        writer.startSession(atSourceTime: .zero)
        let frames = seconds * Int(framesPerSecond)
        for frame in 0..<frames {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            let buffer = try picture(frame: frame, of: frames)
            let time = CMTime(value: CMTimeValue(frame), timescale: framesPerSecond)
            guard adaptor.append(buffer, withPresentationTime: time) else {
                throw ScenarioCheckFailure(
                    expected: "frame \(frame) written",
                    actual: "\(String(describing: writer.error))"
                )
            }
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(frames), timescale: framesPerSecond))
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            writer.finishWriting { done.resume() }
        }
        guard writer.status == .completed else {
            throw ScenarioCheckFailure(expected: "the movie finished", actual: "\(String(describing: writer.error))")
        }
    }

    /// A frame: a dusk sky over dark ground, the sun moving left to right.
    private static func picture(frame: Int, of frames: Int) throws -> CVPixelBuffer {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &made)
        guard let buffer = made else {
            throw ScenarioCheckFailure(expected: "a pixel buffer", actual: "none")
        }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer),
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        )
        guard let context else { throw ScenarioCheckFailure(expected: "a drawing context", actual: "none") }
        let ground = CGFloat(height) * 0.4
        context.setFillColor(CGColor(red: 0.15, green: 0.15, blue: 0.17, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: CGFloat(width), height: ground))
        context.setFillColor(CGColor(red: 0.36, green: 0.43, blue: 0.55, alpha: 1))
        context.fill(CGRect(x: 0, y: ground, width: CGFloat(width), height: CGFloat(height) - ground))
        let progress = CGFloat(frame) / CGFloat(max(1, frames - 1))
        context.setFillColor(CGColor(red: 0.96, green: 0.83, blue: 0.63, alpha: 1))
        context.fillEllipse(in: CGRect(x: 30 + progress * CGFloat(width - 90), y: ground + 40, width: 30, height: 30))
        return buffer
    }
}
#endif
