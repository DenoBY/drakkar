// Records one window, by its window number, to an H.264 MP4: only that window, never the screen around it,
// also while other windows cover it. For Scripts/scenarios.sh, which records the windows a scenario asks for.
//
// Usage: window_recording <window number> <seconds> <out.mp4> [started] [stop]
//        the film is the window at 2× its size in points; [started] is a file made once the first frame is taken;
//        the film ends when [stop] appears, or after <seconds> at the latest
//
// Each frame is a screenshot of the window (ScreenCaptureKit's SCScreenshotManager), not a stream: macOS marks a
// window streamed while its app is behind with its capture capsule over the window's buttons, and a scenario's app
// stays behind the user's.
import AVFoundation
import AppKit
import CoreMedia
import Foundation
import ScreenCaptureKit

/// Frames per second of the film: as many as the screenshots keep up with.
let framesPerSecond = 15

/// Writes pictures into an MP4 at the moments they were taken.
final class FilmWriter {
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private var start: CMTime?

    init(out: URL, width: Int, height: Int) throws {
        try? FileManager.default.removeItem(at: out)
        writer = try AVAssetWriter(outputURL: out, fileType: .mp4)
        input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: 2_400_000,
                    AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                    AVVideoMaxKeyFrameIntervalKey: 60,
                ],
            ]
        )
        input.expectsMediaDataInRealTime = true
        adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
            ]
        )
        writer.add(input)
    }

    /// Adds `image`, taken at `time`.
    func append(_ image: CGImage, at time: CMTime) {
        if start == nil {
            writer.startWriting()
            writer.startSession(atSourceTime: time)
            start = time
        }
        guard input.isReadyForMoreMediaData, let pool = adaptor.pixelBufferPool else { return }
        var made: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
        guard let buffer = made else { return }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer),
            width: CVPixelBufferGetWidth(buffer),
            height: CVPixelBufferGetHeight(buffer),
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        )
        context?.setFillColor(CGColor(gray: 0, alpha: 1))
        context?.fill(CGRect(x: 0, y: 0, width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer)))
        context?.draw(
            image,
            in: CGRect(x: 0, y: 0, width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
        )
        adaptor.append(buffer, withPresentationTime: time)
    }

    func finish() async {
        guard start != nil else { return }
        input.markAsFinished()
        await writer.finishWriting()
    }
}

// ScreenCaptureKit needs a connection to the window server, which an app makes when it starts.
_ = NSApplication.shared
let arguments = CommandLine.arguments
guard arguments.count >= 4, let number = UInt32(arguments[1]), let seconds = Double(arguments[2]) else {
    FileHandle.standardError.write(
        Data("Usage: window_recording <window number> <seconds> <out.mp4> [started] [stop]\n".utf8)
    )
    exit(2)
}
let out = URL(filePath: arguments[3])
let started = arguments.count > 4 ? URL(filePath: arguments[4]) : nil
let stop = arguments.count > 5 ? arguments[5] : nil

do {
    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
    guard let window = content.windows.first(where: { $0.windowID == number }) else {
        FileHandle.standardError.write(Data("No window \(number)\n".utf8))
        exit(1)
    }
    let width = Int((window.frame.width * 2).rounded()) & ~1
    let height = Int((window.frame.height * 2).rounded()) & ~1
    let configuration = SCStreamConfiguration()
    configuration.width = width
    configuration.height = height
    configuration.showsCursor = false
    configuration.ignoreShadowsSingleWindow = true
    let filter = SCContentFilter(desktopIndependentWindow: window)
    let writer = try FilmWriter(out: out, width: width, height: height)
    let clock = ContinuousClock()
    let begin = clock.now
    let interval = Duration.milliseconds(1000 / framesPerSecond)
    var next = begin
    // A busy Mac fails a capture now and then (SCStreamErrorDomain -3811): the film skips that frame and keeps
    // the one before on screen; only a second of failures in a row ends it.
    var failures = 0
    var marked = false
    while clock.now - begin < .seconds(seconds) {
        if let stop, FileManager.default.fileExists(atPath: stop) { break }
        let image: CGImage
        do {
            image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
            failures = 0
        } catch {
            failures += 1
            if failures >= framesPerSecond { throw error }
            next += interval
            if clock.now < next { try await Task.sleep(until: next, clock: clock) }
            continue
        }
        let elapsed = (clock.now - begin) / .milliseconds(1)
        writer.append(image, at: CMTime(value: CMTimeValue(elapsed), timescale: 1000))
        if let started, !marked {
            FileManager.default.createFile(atPath: started.path(percentEncoded: false), contents: nil)
            marked = true
        }
        next += interval
        if clock.now < next { try await Task.sleep(until: next, clock: clock) }
    }
    await writer.finish()
} catch {
    FileHandle.standardError.write(Data("Recording failed: \(error)\n".utf8))
    exit(1)
}
