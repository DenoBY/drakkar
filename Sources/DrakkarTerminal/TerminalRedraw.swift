import Synchronization

nonisolated final class TerminalRedraw: Sendable {
    private struct Seen {
        var awaitsSize: Bool
        var firstOutput: ContinuousClock.Instant?
    }

    private let seen: Mutex<Seen>

    init(afterNewSize: Bool) {
        seen = Mutex(Seen(awaitsSize: afterNewSize))
    }

    var firstOutput: ContinuousClock.Instant? { seen.withLock { $0.firstOutput } }

    func take(_ event: TerminalTap.Event) {
        seen.withLock { seen in
            switch event {
            case .resized: seen = Seen(awaitsSize: false)
            case .output: if !seen.awaitsSize, seen.firstOutput == nil { seen.firstOutput = .now }
            case .partBeforeScrollback, .snapshot, .olderScrollback: break
            }
        }
    }
}

nonisolated final class TerminalCopyReaders: Sendable {
    struct Readers: Sendable {
        var tap: TerminalTap?
        var redraw: TerminalRedraw?
    }

    private let readers = Mutex(Readers())

    var now: Readers { readers.withLock { $0 } }

    func change(_ body: (inout Readers) -> Void) { readers.withLock { body(&$0) } }
}

extension TerminalView {
    private static let redrawSettle = Duration.milliseconds(150)
    private static let frameInterval = Duration.milliseconds(8)

    package func expectRedraw() {
        watchRedraw(afterNewSize: false)
    }

    package func redrawn() async {
        let limit = ContinuousClock.now + elsewhere.redrawLimit
        while heldGrid != nil, .now < limit, (try? await Task.sleep(for: Self.frameInterval)) != nil {}
        await elsewhere.redrawing?.value
    }

    func watchRedraw(afterNewSize: Bool) {
        guard surface != nil else { return }
        elsewhere.redrawing?.cancel()
        let redraw = TerminalRedraw(afterNewSize: afterNewSize)
        elsewhere.readers.change { $0.redraw = redraw }
        readCopies()
        let limit = ContinuousClock.now + elsewhere.redrawLimit
        elsewhere.redrawing = Task { [weak self] in
            var frame = self?.shownFrame
            var hasNewFrame = false
            while .now < limit, (try? await Task.sleep(for: Self.frameInterval)) != nil {
                let shown = self?.shownFrame
                guard let first = redraw.firstOutput else {
                    frame = shown
                    continue
                }
                hasNewFrame = hasNewFrame || shown != frame
                if hasNewFrame, .now - first >= Self.redrawSettle { break }
            }
            self?.endRedraw(redraw)
        }
    }

    func dropRedraw() {
        elsewhere.redrawing?.cancel()
        elsewhere.redrawing = nil
        if let redraw = elsewhere.readers.now.redraw { endRedraw(redraw) }
    }

    private func endRedraw(_ redraw: TerminalRedraw) {
        elsewhere.readers.change { if $0.redraw === redraw { $0.redraw = nil } }
        readCopies()
    }

    /// libghostty sets each frame it has drawn as the contents of its layer.
    private var shownFrame: ObjectIdentifier? {
        surfaceLayer?.contents.map { ObjectIdentifier($0 as AnyObject) }
    }
}
