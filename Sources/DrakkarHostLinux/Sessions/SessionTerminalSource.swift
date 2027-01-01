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
    fileprivate struct State {
        var queue = TerminalCopyQueue<TerminalSize>(owed: .screen)
        var epochBeforeOwed: UInt32? = 0
        var requests = 0
        var parts: Parts?
        var epoch: UInt32 = 0
        var offset: UInt64 = 0
        var size: TerminalSize?
        var hasEnded = false
    }

    fileprivate enum Next { case wait, askForWhatIsOwed }

    fileprivate struct Parts {
        let epoch: UInt32
        let offset: UInt64
        var bytes: [UInt8] = []
    }

    private let state = WaitableState(State())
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
            self?.state.change { $0.hasEnded = true }
        }
        reading.withLock { $0 = task }
    }

    deinit { close() }

    func next() async -> TerminalPiece? {
        while !Task.isCancelled {
            let (piece, isOver) = state.withLock { ($0.queue.takeFirst(), $0.isOver) }
            if let piece { return piece }
            if isOver { return nil }
            await state.changed { $0.queue.pieces.isEmpty && !$0.isOver }
        }
        return nil
    }

    func requestSnapshot(_ scope: TerminalSnapshotScope) {
        state.change { $0.queue.owe(scope) }
        askForWhatIsOwed()
    }

    func close() {
        reading.withLock { $0.take() }?.cancel()
        let wasOpen = state.withLock { state in
            defer { state.hasEnded = true }
            _ = state.queue.takeAll()
            return !state.hasEnded
        }
        state.change { _ in }
        guard wasOpen else { return }
        Task { [session, link, stream] in
            _ = try? await link.call(.terminalDetach, TerminalDetachParams(sessionId: session, streamId: stream))
        }
    }

    private func take(_ chunk: DataChunk) {
        guard let content = SessionCopyChunk(bytes: chunk.bytes) else { return }
        var next = Next.wait
        state.change { state in
            next =
                chunk.flags.contains(.snapshot)
                ? state.add(snapshot: content, of: chunk) : state.add(output: content, of: chunk)
        }
        if next == .askForWhatIsOwed { askForWhatIsOwed() }
    }

    private func askForWhatIsOwed() {
        let request = state.withLock { state -> (number: Int, scope: TerminalSnapshotScope)? in
            guard let owed = state.queue.owed, !state.hasEnded else { return nil }
            state.requests += 1
            state.epochBeforeOwed = nil
            return (state.requests, owed)
        }
        guard let request else { return }
        Task { [weak self, link, stream] in
            let params = SessionCopySnapshotParams(streamId: stream, request.scope)
            guard let asked = try? await link.call(.sessionCopySnapshot, params) else { return }
            self?.answered(request.number, after: asked.epochBefore)
        }
    }

    private func answered(_ request: Int, after epoch: UInt32) {
        let isLost = state.withLock { state in
            guard state.requests == request, state.queue.owed != nil else { return false }
            state.epochBeforeOwed = epoch
            return state.isOwedReplacedOnItsWay
        }
        if isLost { askForWhatIsOwed() }
    }
}

extension SessionTerminalCopy.State {
    var isOver: Bool { hasEnded && queue.pieces.isEmpty }

    var isOwedReplacedOnItsWay: Bool { queue.owed != nil && epochBeforeOwed.map { epoch > $0 } ?? false }

    mutating func add(snapshot part: SessionCopyChunk, of chunk: DataChunk) -> SessionTerminalCopy.Next {
        if parts?.epoch != chunk.epoch { parts = SessionTerminalCopy.Parts(epoch: chunk.epoch, offset: chunk.offset) }
        parts?.bytes += part.content
        guard part.isLastPart, let whole = parts else { return .wait }
        parts = nil
        if chunk.flags.contains(.lastScreen), !queue.awaitsSnapshot { return .wait }
        if whole.offset != offset, !queue.awaitsSnapshot { queue.fallBehind() }
        // A chunk of the new size alone may have been dropped for this snapshot.
        if part.size != size, !queue.awaitsSnapshot { queue.add(part.size) }
        let isAnswer = queue.owed.map { part.scope >= $0 } ?? false
        let isNeeded = isAnswer || queue.awaitsSnapshot || part.size != size
        epoch = whole.epoch
        offset = whole.offset
        size = part.size
        if isNeeded { queue.add(snapshot: part.scope, whole.bytes, part.size) }
        return isOwedReplacedOnItsWay ? .askForWhatIsOwed : .wait
    }

    mutating func add(output: SessionCopyChunk, of chunk: DataChunk) -> SessionTerminalCopy.Next {
        guard chunk.epoch == epoch else { return .wait }
        offset = chunk.offset + UInt64(output.content.count)
        let isNewSize = output.size != size
        size = output.size
        guard !queue.awaitsSnapshot else { return .wait }
        if isNewSize { queue.add(output.size) }
        guard !output.content.isEmpty else { return .wait }
        let isQueued = output.content.withUnsafeBufferPointer {
            queue.add(output: $0, joiningUpTo: DataChunk.maximumBytes)
        }
        guard !isQueued else { return .wait }
        queue.fallBehind()
        return .askForWhatIsOwed
    }
}
