// Records one window, by its window number, to an H.264 MP4: only that window, never the screen around it,
// also while other windows cover it. For Scripts/scenarios.sh, which records the windows a scenario asks for.
//
// Usage: window_recording --can-capture   prints yes or no: whether this process may capture the screen, asking no one
//        window_recording <window number> <seconds> <out.mp4> [started] [stop] [also] [shown]
//        the film is the window at 2× its size in points; [started] is a file made once the first frame is taken;
//        the film ends when [stop] appears, or after <seconds> at the latest; [also] is the window numbers,
//        comma-separated, of the app's other windows that show over the window's place in the film, such as Scratch;
//        [shown] is a file the app keeps with the numbers of those it shows now
//
// Each frame is a screenshot of the window (ScreenCaptureKit's SCScreenshotManager), not a stream: macOS marks a
// window streamed while its app is behind with its capture capsule over the window's buttons, and a scenario's app
// stays behind the user's.
import AVFoundation
import AppKit
import CoreMedia
import Foundation
import ScreenCaptureKit

/// Frames per second of the film: as many as the screenshots keep up with; WINDOW_RECORDING_FPS for another.
let framesPerSecond = ProcessInfo.processInfo.environment["WINDOW_RECORDING_FPS"].flatMap { Int($0) } ?? 15
/// Bits per second of the film; WINDOW_RECORDING_BITRATE for a film that is edited further, which wants its text
/// sharp.
let bitRate = ProcessInfo.processInfo.environment["WINDOW_RECORDING_BITRATE"].flatMap { Int($0) } ?? 2_400_000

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
                    AVVideoAverageBitRateKey: bitRate,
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

    /// Ends the film.
    ///
    /// - Returns: Why the MP4 is not a whole film, or nil when it is.
    func finish() async -> String? {
        guard start != nil else { return "no frame was taken" }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else {
            return "the film was not written: \(writer.error.map { "\($0)" } ?? "status \(writer.status.rawValue)")"
        }
        return nil
    }
}

/// The last picture of each window shown over the filmed one, by its place.
nonisolated(unsafe) var lastPictures: [String: CGImage] = [:]

/// `image` with each of `others` drawn over it at its place; `nil` when one cannot be taken and was never taken.
func composed(
    _ image: CGImage,
    with others: [(filter: SCContentFilter, configuration: SCStreamConfiguration, place: CGRect)]
) async -> CGImage? {
    guard !others.isEmpty else { return image }
    let context = CGContext(
        data: nil,
        width: image.width,
        height: image.height,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    )
    guard let context else { return nil }
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    for other in others {
        let key = "\(other.place)"
        let taken = try? await SCScreenshotManager.captureImage(
            contentFilter: other.filter,
            configuration: other.configuration
        )
        // A capture that fails now and then keeps the window's last picture: it would blink out of the film.
        guard let picture = taken ?? lastPictures[key] else { return nil }
        lastPictures[key] = picture
        // The window's own shadow, as macOS draws one under a window in front.
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -12), blur: 40, color: CGColor(gray: 0, alpha: 0.5))
        let flipped = CGRect(
            x: other.place.minX,
            y: CGFloat(image.height) - other.place.maxY,
            width: other.place.width,
            height: other.place.height
        )
        context.draw(picture, in: flipped)
        context.restoreGState()
    }
    return context.makeImage()
}

// ScreenCaptureKit needs a connection to the window server, which an app makes when it starts.
_ = NSApplication.shared
let arguments = CommandLine.arguments
// Without Screen Recording a capture would make macOS ask the user on their screen: never try it then.
if arguments.count == 2, arguments[1] == "--can-capture" {
    print(CGPreflightScreenCaptureAccess() ? "yes" : "no")
    exit(0)
}
guard CGPreflightScreenCaptureAccess() else {
    FileHandle.standardError.write(Data("No Screen Recording for this process: not filmed\n".utf8))
    exit(1)
}
guard arguments.count >= 4, let number = UInt32(arguments[1]), let seconds = Double(arguments[2]) else {
    FileHandle.standardError.write(
        Data("Usage: window_recording <window number> <seconds> <out.mp4> [started] [stop]\n".utf8)
    )
    exit(2)
}
let out = URL(filePath: arguments[3])
let started = arguments.count > 4 ? URL(filePath: arguments[4]) : nil
let stop = arguments.count > 5 ? arguments[5] : nil
let also = Set((arguments.count > 6 ? arguments[6] : "").split(separator: ",").compactMap { UInt32($0) })
let shownFile = arguments.count > 7 ? arguments[7] : nil

/// Which of `also` show now: as `shownFile` names them, else as the window server says, which for an app kept
/// behind the user's windows can say not on screen while they are.
func showing(_ other: SCWindow) -> Bool {
    guard also.contains(other.windowID) else { return false }
    guard let shownFile else { return other.isOnScreen }
    let named = (try? String(contentsOfFile: shownFile, encoding: .utf8)) ?? ""
    return named.split(whereSeparator: { $0 == "," || $0.isNewline }).contains { UInt32($0) == other.windowID }
}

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
    /// The other windows on screen now, each with its place over the filmed one in the film's pixels.
    ///
    /// Each is taken on its own, as the window is: covered by other apps or on another desktop they still come.
    func shownOthers() async -> [(filter: SCContentFilter, configuration: SCStreamConfiguration, place: CGRect)] {
        guard !also.isEmpty,
            let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        else { return [] }
        return content.windows.filter(showing).map { other in
            let own = SCStreamConfiguration()
            own.width = Int((other.frame.width * 2).rounded())
            own.height = Int((other.frame.height * 2).rounded())
            own.showsCursor = false
            own.ignoreShadowsSingleWindow = true
            // Both frames count from the top left of the screens, as the place does.
            let x = (other.frame.minX - window.frame.minX) * 2
            let y = (other.frame.minY - window.frame.minY) * 2
            let place = CGRect(x: x, y: y, width: other.frame.width * 2, height: other.frame.height * 2)
            return (SCContentFilter(desktopIndependentWindow: other), own, place)
        }
    }
    var others = await shownOthers()
    var othersRead = ContinuousClock.now
    let writer = try FilmWriter(out: out, width: width, height: height)
    let clock = ContinuousClock()
    let begin = clock.now
    let interval = Duration.milliseconds(1000 / framesPerSecond)
    var next = begin
    // A busy Mac fails a capture now and then (SCStreamErrorDomain -3811): the film skips that frame and keeps the
    // one before on screen; three seconds of failures in a row end the film with what it has.
    var failures = 0
    var endedEarly: String?
    var marked = false
    while clock.now - begin < .seconds(seconds) {
        if let stop, FileManager.default.fileExists(atPath: stop) { break }
        var image: CGImage
        do {
            image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
            failures = 0
        } catch {
            failures += 1
            if failures >= framesPerSecond * 3 {
                endedEarly = "Film ended early: \(error)"
                break
            }
            next += interval
            if clock.now < next { try await Task.sleep(until: next, clock: clock) }
            continue
        }
        if !also.isEmpty {
            if clock.now - othersRead > .milliseconds(400) {
                others = await shownOthers()
                othersRead = clock.now
            }
            image = await composed(image, with: others) ?? image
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
    let unfinished = await writer.finish()
    if let problem = endedEarly ?? unfinished {
        FileHandle.standardError.write(Data("\(problem)\n".utf8))
        exit(1)
    }
} catch {
    FileHandle.standardError.write(Data("Recording failed: \(error)\n".utf8))
    exit(1)
}
