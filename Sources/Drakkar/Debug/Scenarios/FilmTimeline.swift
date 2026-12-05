#if DEBUG
import AppKit
import Foundation

/// What a film shows when, for its post-processing: beats with their captions, clicks, the pointer's moves between
/// them and keys, all in the film's seconds and pixels, and the parts a shorter cut keeps.
///
/// The film is the window at twice its size in points, as `Scripts/window_recording.swift` takes it. Its times count
/// from the film's first frame: the recorder marks it with `<stem>.recording`, a moment before the steps start.
@MainActor
final class FilmTimeline {
    private struct Beat: Encodable {
        let name: String
        let caption: String
        /// The shortcut of the beat's action, as `⇧⌘E`.
        let keys: String?
        let start: Double
        var end: Double
        /// True for a beat the README's cut keeps.
        let readme: Bool
    }

    private struct Click: Encodable {
        let time: Double
        let point: [Double]
    }

    private struct Key: Encodable {
        let time: Double
        let key: String
    }

    private struct File: Encodable {
        let width: Int
        let height: Int
        let duration: Double
        let beats: [Beat]
        let clicks: [Click]
        /// Where the pointer goes without a click, out of the way of what the film shows.
        let moves: [Click]
        let keys: [Key]
        /// The README's cut: `[start, end]` of each run of beats it keeps, in the film's seconds.
        let readme: [[Double]]
    }

    private let window: NSWindow
    private let clock = ContinuousClock()
    private let start: ContinuousClock.Instant
    private let started = Date()
    private var beats: [Beat] = []
    private var clicks: [Click] = []
    private var moves: [Click] = []
    private var keys: [Key] = []

    init(window: NSWindow) {
        self.window = window
        start = clock.now
    }

    private var now: Double { (clock.now - start) / .seconds(1) }

    /// Starts the beat `name` with `caption` and ends the one before.
    func beat(_ name: String, caption: String, keys: String? = nil, readme: Bool = false) {
        endBeat()
        beats.append(Beat(name: name, caption: caption, keys: keys, start: now, end: now, readme: readme))
    }

    /// A click at `point` in window coordinates, now.
    func click(at point: NSPoint) {
        let rect = film(NSRect(origin: point, size: .zero))
        clicks.append(Click(time: now, point: [rect[0], rect[1]]))
    }

    /// The pointer moves to `point` in window coordinates, now, and clicks nothing.
    func move(to point: NSPoint) {
        let rect = film(NSRect(origin: point, size: .zero))
        moves.append(Click(time: now, point: [rect[0], rect[1]]))
    }

    /// A key pressed now, named as its key cap shows it.
    func key(_ name: String) {
        keys.append(Key(time: now, key: name))
    }

    /// Writes the timeline beside the film `<n>-…<id>.mp4` being made in `folder`, as `<n>-…<id>.timeline.json`.
    func write(beside id: String, in folder: URL) throws {
        endBeat()
        let marker = ".recording"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        let mark = names.filter { $0.hasSuffix("-\(id)\(marker)") }.sorted().last
        let stem = mark.map { String($0.dropLast(marker.count)) } ?? id
        let firstFrame = mark.flatMap { name in
            let path = folder.appending(path: name).path(percentEncoded: false)
            return (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
        }
        let lead = firstFrame.map { max(0, started.timeIntervalSince($0)) } ?? 0
        let shift = { (time: Double) in ((time + lead) * 1000).rounded() / 1000 }
        let shifted = beats.map { beat in
            Beat(
                name: beat.name,
                caption: beat.caption,
                keys: beat.keys,
                start: shift(beat.start),
                end: shift(beat.end),
                readme: beat.readme
            )
        }
        var cut: [[Double]] = []
        for beat in shifted where beat.readme {
            if let last = cut.last, abs(last[1] - beat.start) < 0.01 {
                cut[cut.count - 1][1] = beat.end
            } else {
                cut.append([beat.start, beat.end])
            }
        }
        let size = window.frame.size
        let file = File(
            width: Int((size.width * 2).rounded()) & ~1,
            height: Int((size.height * 2).rounded()) & ~1,
            duration: shift(now),
            beats: shifted,
            clicks: clicks.map { Click(time: shift($0.time), point: $0.point) },
            moves: moves.map { Click(time: shift($0.time), point: $0.point) },
            keys: keys.map { Key(time: shift($0.time), key: $0.key) },
            readme: cut
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(file).write(to: folder.appending(path: "\(stem).timeline.json"))
    }

    private func endBeat() {
        guard !beats.isEmpty else { return }
        beats[beats.count - 1].end = now
    }

    /// `rect` in window coordinates as `[x, y, width, height]` in the film's pixels from its top left.
    private func film(_ rect: NSRect) -> [Double] {
        let height = window.frame.height
        return [rect.minX * 2, (height - rect.maxY) * 2, rect.width * 2, rect.height * 2].map(Double.init)
    }
}
#endif
