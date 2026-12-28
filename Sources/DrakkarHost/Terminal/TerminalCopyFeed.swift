import DrakkarProtocol
import Synchronization

/// One client's part of a terminal's copy: its own queue, so that a slow client holds up neither the terminal nor the
/// other clients.
///
/// A client that misses output gets a snapshot of the screen in place of it, once it takes what is still queued. A
/// snapshot with the scrollback goes to its end first: only another one replaces it.
final class TerminalCopyFeed: TerminalFeed {
    fileprivate struct Item {
        let scope: TerminalSnapshotScope?
        var bytes: [UInt8]
        let epoch: UInt32
        let offset: UInt64
    }

    fileprivate struct State {
        var items: [Item] = []
        var taken = 0
        var queuedOutput = 0
        var epoch: UInt32 = 0
        var wanted: TerminalSnapshotScope? = .screen
        var isBehind = true
        var isOpen = false
        var hasEnded = false
        var stream: UInt32?
        var waiting: [CheckedContinuation<Void, Never>] = []
    }

    fileprivate enum Step {
        case take(DataChunk)
        case ask
        case wait
        case end
    }

    private let state = Mutex(State())
    private let ask: @Sendable () async -> Void
    private let leave: @Sendable (TerminalCopyFeed) async -> Void

    init(ask: @escaping @Sendable () async -> Void, leave: @escaping @Sendable (TerminalCopyFeed) async -> Void) {
        self.ask = ask
        self.leave = leave
    }

    // MARK: - The client

    var chunks: AsyncStream<DataChunk> { AsyncStream { await self.next() } }

    var partBytes: Int? { TerminalLimits.partBytes }

    func goes(on stream: UInt32) { state.withLock { $0.stream = stream } }

    func resync() async {
        let missed = state.withLock { state in
            // A snapshot on its way already makes up for what the client's connection dropped.
            guard !state.isBehind, !state.items.contains(where: { $0.scope != nil }) else { return false }
            state.missOutput()
            state.wanted = state.wanted ?? .screen
            return true
        }
        if missed { await ask() }
    }

    func requestHistory() async {
        state.withLock { $0.wanted = .scrollback }
        await ask()
    }

    func detach() async {
        await leave(self)
    }

    private func next() async -> DataChunk? {
        while !Task.isCancelled {
            switch state.withLock({ $0.step() }) {
            case .take(let chunk): return chunk
            case .ask: await ask()
            case .wait: await somethingNew { $0.isIdle }
            case .end: return nil
            }
        }
        return nil
    }

    func opened() async -> Bool {
        while !Task.isCancelled {
            let (isOpen, hasEnded) = state.withLock { ($0.isOpen, $0.hasEnded) }
            if isOpen || hasEnded { return isOpen && !hasEnded }
            await somethingNew { !$0.isOpen && !$0.hasEnded }
        }
        return false
    }

    private func somethingNew(while isWaiting: @Sendable (borrowing State) -> Bool) async {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let goesOn = state.withLock { state in
                    guard !Task.isCancelled, isWaiting(state) else { return true }
                    state.waiting.append(continuation)
                    return false
                }
                if goesOn { continuation.resume() }
            }
        } onCancel: {
            change { _ in }
        }
    }

    // MARK: - The terminal

    var stream: UInt32? { state.withLock { $0.stream } }

    var wanted: TerminalSnapshotScope? { state.withLock { $0.wanted } }

    func open() { change { $0.isOpen = true } }

    func end() { change { $0.hasEnded = true } }

    func wantScreen() { change { $0.wanted = $0.wanted ?? .screen } }

    func take(output bytes: [UInt8], at offset: UInt64) { change { $0.add(bytes, at: offset) } }

    func take(_ scope: TerminalSnapshotScope, _ bytes: [UInt8], at offset: UInt64) {
        change { $0.add(scope, bytes, at: offset) }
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

extension TerminalCopyFeed.State {
    fileprivate var isIdle: Bool { items.isEmpty && !hasEnded && (!isBehind || wanted != nil) }

    fileprivate mutating func step() -> TerminalCopyFeed.Step {
        if let chunk = nextChunk() { return .take(chunk) }
        if hasEnded { return .end }
        guard isBehind, wanted == nil else { return .wait }
        wanted = .screen
        return .ask
    }

    private mutating func nextChunk() -> DataChunk? {
        guard let item = items.first else { return nil }
        let end = min(taken + DataChunk.maximumBytes, item.bytes.count)
        let isSnapshot = item.scope != nil
        let chunk = DataChunk(
            stream: 0,
            epoch: item.epoch,
            offset: isSnapshot ? item.offset : item.offset + UInt64(taken),
            flags: isSnapshot ? .snapshot : [],
            bytes: Array(item.bytes[taken..<end])
        )
        if !isSnapshot { queuedOutput -= chunk.bytes.count }
        taken = end
        if end == item.bytes.count {
            items.removeFirst()
            taken = 0
        }
        return chunk
    }

    fileprivate mutating func add(_ bytes: [UInt8], at offset: UInt64) {
        guard !isBehind, !hasEnded, !bytes.isEmpty else { return }
        guard queuedOutput + bytes.count <= TerminalLimits.queueBytes else { return missOutput() }
        queuedOutput += bytes.count
        if let last = items.indices.last, items[last].scope == nil,
            items[last].bytes.count + bytes.count <= DataChunk.maximumBytes
        {
            items[last].bytes += bytes
        } else {
            items.append(TerminalCopyFeed.Item(scope: nil, bytes: bytes, epoch: epoch, offset: offset))
        }
    }

    fileprivate mutating func add(_ scope: TerminalSnapshotScope, _ bytes: [UInt8], at offset: UInt64) {
        guard !hasEnded else { return }
        guard scope == .screen || wanted == .scrollback else {
            // Another client's: the terminal dropped for it what this one has not got.
            isBehind = true
            wanted = .screen
            return
        }
        dropAll { scope == .scrollback || $0.scope != .scrollback }
        queuedOutput = 0
        epoch += 1
        items.append(TerminalCopyFeed.Item(scope: scope, bytes: bytes, epoch: epoch, offset: offset))
        isBehind = false
        if wanted == scope { wanted = nil }
    }

    fileprivate mutating func missOutput() {
        dropAll { $0.scope == nil }
        queuedOutput = 0
        isBehind = true
    }

    private mutating func dropAll(where isDropped: (TerminalCopyFeed.Item) -> Bool) {
        if let first = items.first, isDropped(first) { taken = 0 }
        items.removeAll(where: isDropped)
    }
}
