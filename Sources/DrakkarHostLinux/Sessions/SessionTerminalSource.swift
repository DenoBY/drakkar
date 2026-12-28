import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

final class SessionTerminalSource: TerminalSource {
    private enum Act {
        case type([UInt8])
        case hold(TerminalSize?)
        case keepForNextRun(TerminalAgent?)
        case open(CheckedContinuation<(any TerminalCopy)?, Never>)
    }

    private let acts: AsyncStream<Act>.Continuation

    init(of session: TerminalSessionID, link: SessionLink) {
        let (acts, teller) = AsyncStream.makeStream(of: Act.self)
        self.acts = teller
        Task {
            var last: SessionTerminalCopy?
            for await act in acts {
                switch act {
                case .type(let bytes): _ = try? await link.call(.sessionType, SessionTypeParams(bytes: Data(bytes)))
                case .hold(let size): _ = try? await link.call(.sessionHold, SessionHoldParams(size: size))
                case .keepForNextRun(let agent):
                    let json = agent.flatMap { try? JSONValue(encoding: $0) }
                    _ = try? await link.call(.sessionAgent, SessionAgentParams(agent: json))
                case .open(let opened):
                    last?.close()
                    last = (try? await link.copy())
                        .map { SessionTerminalCopy(of: session, stream: $0.stream, $0.chunks, link: link) }
                    opened.resume(returning: last)
                }
            }
        }
    }

    func finish() { acts.finish() }

    func openCopy() async -> (any TerminalCopy)? {
        await withCheckedContinuation { opened in
            if case .enqueued = acts.yield(.open(opened)) { return }
            opened.resume(returning: nil)
        }
    }

    func write(_ bytes: [UInt8]) { acts.yield(.type(bytes)) }

    func hold(_ size: TerminalSize?) { acts.yield(.hold(size)) }

    func keepForNextRun(_ agent: TerminalAgent?) { acts.yield(.keepForNextRun(agent)) }
}

final class SessionTerminalCopy: TerminalCopy {
    static let queueLimit = 1 << 20

    fileprivate struct State {
        var queue: [TerminalPiece] = []
        var queuedOutput = 0
        var owed: TerminalSnapshotScope? = .screen
        var epochBeforeOwed: UInt32? = 0
        var requests = 0
        var parts: Parts?
        var epoch: UInt32 = 0
        var offset: UInt64 = 0
        var size: TerminalSize?
        var hasEnded = false
        var waiting: [CheckedContinuation<Void, Never>] = []
    }

    fileprivate enum Next { case wait, askForWhatIsOwed }

    fileprivate struct Parts {
        let epoch: UInt32
        let offset: UInt64
        var bytes: [UInt8] = []
    }

    private let state = Mutex(State())
    private let session: TerminalSessionID
    private let link: SessionLink
    private let stream: UInt32
    private let reading = Mutex<Task<Void, Never>?>(nil)

    init(of session: TerminalSessionID, stream: UInt32, _ chunks: InboundStream, link: SessionLink) {
        self.session = session
        self.link = link
        self.stream = stream
        let task = Task { [weak self] in
            do {
                for try await chunk in chunks { self?.take(chunk) }
            } catch {}
            self?.change { $0.hasEnded = true }
        }
        reading.withLock { $0 = task }
    }

    deinit { close() }

    func next() async -> TerminalPiece? {
        while !Task.isCancelled {
            let (piece, isOver) = state.withLock { ($0.takeFirst(), $0.isOver) }
            if let piece { return piece }
            if isOver { return nil }
            await somethingNew()
        }
        return nil
    }

    func requestSnapshot(_ scope: TerminalSnapshotScope) {
        change { $0.owe($0.queue.holdsScrollback || $0.owed == .scrollback ? .scrollback : scope) }
        askForWhatIsOwed()
    }

    func close() {
        reading.withLock { $0.take() }?.cancel()
        let wasOpen = state.withLock { state in
            defer { state.hasEnded = true }
            state.queue = []
            return !state.hasEnded
        }
        change { _ in }
        guard wasOpen else { return }
        Task { [session, link, stream] in
            _ = try? await link.call(.terminalDetach, TerminalDetachParams(sessionId: session, streamId: stream))
        }
    }

    private func take(_ chunk: DataChunk) {
        guard let content = SessionCopyChunk(bytes: chunk.bytes) else { return }
        var next = Next.wait
        change { state in
            next =
                chunk.flags.contains(.snapshot)
                ? state.add(snapshot: content, of: chunk) : state.add(output: content, of: chunk)
        }
        if next == .askForWhatIsOwed { askForWhatIsOwed() }
    }

    private func askForWhatIsOwed() {
        let request = state.withLock { state -> (number: Int, scope: TerminalSnapshotScope)? in
            guard let owed = state.owed, !state.hasEnded else { return nil }
            state.requests += 1
            state.epochBeforeOwed = nil
            return (state.requests, owed)
        }
        guard let request else { return }
        Task { [weak self, link, stream] in
            let params = SessionCopySnapshotParams(streamId: stream, withScrollback: request.scope == .scrollback)
            guard let asked = try? await link.call(.sessionCopySnapshot, params) else { return }
            self?.answered(request.number, after: asked.epochBefore)
        }
    }

    private func answered(_ request: Int, after epoch: UInt32) {
        let isLost = state.withLock { state in
            guard state.requests == request, state.owed != nil else { return false }
            state.epochBeforeOwed = epoch
            return state.isOwedReplacedOnItsWay
        }
        if isLost { askForWhatIsOwed() }
    }

    private func somethingNew() async {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let goesOn = state.withLock { state in
                    guard !Task.isCancelled, state.queue.isEmpty, !state.isOver else { return true }
                    state.waiting.append(continuation)
                    return false
                }
                if goesOn { continuation.resume() }
            }
        } onCancel: {
            change { _ in }
        }
    }

    private func change(_ body: (inout State) -> Void) {
        let waiting = state.withLock { state in
            body(&state)
            defer { state.waiting = [] }
            return state.waiting
        }
        for continuation in waiting { continuation.resume() }
    }
}

extension SessionTerminalCopy.State {
    var isOver: Bool { hasEnded && queue.isEmpty }

    var isOwedReplacedOnItsWay: Bool { owed != nil && epochBeforeOwed.map { epoch > $0 } ?? false }

    mutating func takeFirst() -> TerminalPiece? {
        guard !queue.isEmpty else { return nil }
        let piece = queue.removeFirst()
        if case .output(let bytes) = piece { queuedOutput -= bytes.count }
        return piece
    }

    mutating func owe(_ scope: TerminalSnapshotScope) {
        owed = scope
        queue = []
        queuedOutput = 0
    }

    mutating func add(snapshot part: SessionCopyChunk, of chunk: DataChunk) -> SessionTerminalCopy.Next {
        if parts?.epoch != chunk.epoch { parts = SessionTerminalCopy.Parts(epoch: chunk.epoch, offset: chunk.offset) }
        parts?.bytes += part.content
        guard part.isLastPart, let whole = parts else { return .wait }
        parts = nil
        let isLastScreen = chunk.flags.contains(.lastScreen)
        if isLastScreen, owed == nil { return .wait }
        let hasGap = whole.offset != offset || part.size != size
        epoch = whole.epoch
        offset = whole.offset
        size = part.size
        if owed == .scrollback, part.scope == .screen, !isLastScreen {
            return isOwedReplacedOnItsWay ? .askForWhatIsOwed : .wait
        }
        guard owed != nil || hasGap else { return .wait }
        owed = nil
        queue.removeAll { if case .snapshot = $0 { false } else { true } }
        queuedOutput = 0
        queue.append(.snapshot(part.scope, whole.bytes, part.size))
        return .wait
    }

    mutating func add(output: SessionCopyChunk, of chunk: DataChunk) -> SessionTerminalCopy.Next {
        guard chunk.epoch == epoch else { return .wait }
        offset = chunk.offset + UInt64(output.content.count)
        let isNewSize = output.size != size
        size = output.size
        guard owed == nil else { return .wait }
        if isNewSize { queue.append(.resized(output.size)) }
        guard !output.content.isEmpty else { return .wait }
        guard queuedOutput + output.content.count <= SessionTerminalCopy.queueLimit else {
            owe(queue.holdsScrollback ? .scrollback : .screen)
            return .askForWhatIsOwed
        }
        queuedOutput += output.content.count
        if case .output(let last) = queue.last, last.count + output.content.count <= DataChunk.maximumBytes {
            queue[queue.count - 1] = .output(last + output.content)
        } else {
            queue.append(.output(output.content))
        }
        return .wait
    }
}

extension [TerminalPiece] {
    fileprivate var holdsScrollback: Bool {
        contains { if case .snapshot(.scrollback, _, _) = $0 { true } else { false } }
    }
}
