import DrakkarHost
import DrakkarProtocol
import Synchronization

/// A terminal whose program the test plays.
///
/// A snapshot of it names the point of the output it was taken at, and one with the scrollback, a row a line, holds the
/// output up to there.
package final class FakeTerminal: TerminalSource {
    package enum Act: Hashable, Sendable {
        case wrote(String)
        case held(TerminalSize?)
    }

    private struct State {
        var printed: [UInt8] = []
        var size: TerminalSize
        var window = FakeTerminal.windowSize
        var held: TerminalSize?
        var acts: [Act] = []
        var owners: [TerminalAgent?] = []
        var copy: FakeTerminalCopy?
        var opened = 0
        var isRunning = true

        mutating func takeSize() {
            let new = held ?? window
            guard new != size else { return }
            size = new
            copy?.add(.resized(new))
        }
    }

    package func resizeWindow(_ size: TerminalSize) {
        state.withLock { state in
            state.window = size
            state.takeSize()
        }
    }

    package static let windowSize = TerminalSize(cols: 120, rows: 40)

    private let state = Mutex(State(size: FakeTerminal.windowSize))
    package let opening = Latch(isOpen: true)
    /// Holds a snapshot while it is closed, as an escape sequence left open does.
    package let snapping = Latch(isOpen: true)

    package init() {}

    package var printed: [UInt8] { state.withLock { $0.printed } }
    package var acts: [Act] { state.withLock { $0.acts } }
    package var typed: String {
        acts.compactMap { if case .wrote(let text) = $0 { text } else { nil } }.joined()
    }
    package var holds: [TerminalSize?] {
        acts.compactMap { act -> TerminalSize?? in if case .held(let size) = act { size } else { nil } }
    }
    package var owners: [TerminalAgent?] { state.withLock { $0.owners } }
    package var copy: FakeTerminalCopy? { state.withLock { $0.copy } }
    package var opened: Int { state.withLock { $0.opened } }

    package func print(_ text: String) { print(Array(text.utf8)) }

    package func print(_ bytes: [UInt8]) {
        state.withLock { state in
            state.printed += bytes
            state.copy?.add(.output(bytes))
        }
    }

    package func dropOutput() {
        state.withLock { $0.copy?.fallBehind() }
    }

    package func finish() {
        state.withLock { state in
            state.isRunning = false
            state.copy?.end()
        }
    }

    // MARK: - TerminalSource

    package func openCopy() async -> (any TerminalCopy)? {
        await opening.wait()
        return state.withLock { state in
            guard state.isRunning else { return nil }
            state.copy?.end()
            let copy = FakeTerminalCopy(of: self)
            state.copy = copy
            state.opened += 1
            return copy
        }
    }

    package func write(_ bytes: [UInt8]) {
        state.withLock { $0.acts.append(.wrote(String(validating: bytes, as: UTF8.self) ?? "")) }
    }

    package func hold(_ size: TerminalSize?) {
        state.withLock { state in
            state.acts.append(.held(size))
            state.held = size
            state.takeSize()
        }
    }

    package func keepForNextRun(_ agent: TerminalAgent?) { state.withLock { $0.owners.append(agent) } }

    fileprivate func snapshot(_ scope: TerminalSnapshotScope, for copy: FakeTerminalCopy) -> TerminalPiece? {
        state.withLock { state in
            guard copy.answers(scope) else { return nil }
            let end = state.printed.count
            func head(_ words: String) -> [UInt8] { Array("<\(words)>".utf8) }
            if scope == .screen { return .snapshot(scope, head("screen \(end)"), state.size) }
            let starts = [0] + state.printed.indices.filter { state.printed[$0] == 0x0A }.map { $0 + 1 }
            guard case .tail(let rows) = scope, starts.count - 1 > rows else {
                return .snapshot(.scrollback, head("history \(end)") + state.printed, state.size)
            }
            let tail = state.printed[starts[starts.count - 1 - rows]...]
            return .snapshot(scope, head("tail \(end) \(tail.count)") + tail, state.size)
        }
    }
}

extension FakeTerminal: PlayedTerminal {
    package var source: any TerminalSource { self }

    package func typedText() async -> String { typed }
    package func programSize() async -> TerminalSize { state.withLock { $0.size } }
}

package final class FakeTerminalCopy: TerminalCopy {
    private struct State {
        var queue: [TerminalPiece] = []
        var owed: TerminalSnapshotScope? = .screen
        var awaitsSnapshot = true
        var requests: [TerminalSnapshotScope] = []
        var isClosed = false
        var hasEnded = false
    }

    private let state = Mutex(State())
    private let terminal: FakeTerminal
    private let news: AsyncStream<Void>
    private let newsTeller: AsyncStream<Void>.Continuation

    fileprivate init(of terminal: FakeTerminal) {
        self.terminal = terminal
        (news, newsTeller) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    }

    package var requests: [TerminalSnapshotScope] { state.withLock { $0.requests } }
    package var isTaken: Bool { state.withLock { $0.owed == nil && $0.queue.isEmpty } }
    package var isClosed: Bool { state.withLock { $0.isClosed } }

    fileprivate func add(_ piece: TerminalPiece) {
        state.withLock { if !$0.awaitsSnapshot, !$0.hasEnded { $0.queue.append(piece) } }
        newsTeller.yield()
    }

    fileprivate func end() {
        state.withLock { $0.hasEnded = true }
        newsTeller.yield()
    }

    fileprivate func fallBehind() {
        state.withLock { state in
            state.queue = [.gap]
            state.owed = max(state.owed ?? .screen, .screen)
            state.awaitsSnapshot = true
        }
        newsTeller.yield()
    }

    fileprivate func answers(_ scope: TerminalSnapshotScope) -> Bool {
        state.withLock { state in
            guard state.owed == scope, state.queue.isEmpty else { return false }
            state.owed = nil
            state.awaitsSnapshot = false
            return true
        }
    }

    // MARK: - TerminalCopy

    package func next() async -> TerminalPiece? {
        while !Task.isCancelled {
            let piece = state.withLock { $0.queue.isEmpty ? nil : $0.queue.removeFirst() }
            if let piece { return piece }
            let (isOwed, hasEnded) = state.withLock { ($0.owed != nil, $0.hasEnded && $0.queue.isEmpty) }
            if hasEnded { return nil }
            if isOwed {
                await terminal.snapping.wait()
                // A request made meanwhile may have raised it.
                if let owed = state.withLock({ $0.owed }), let snapshot = terminal.snapshot(owed, for: self) {
                    return snapshot
                }
            } else {
                for await _ in news { break }
            }
        }
        return nil
    }

    package func requestSnapshot(_ scope: TerminalSnapshotScope) {
        state.withLock { state in
            state.requests.append(scope)
            state.owed = max(state.owed ?? scope, scope)
        }
        newsTeller.yield()
    }

    package func close() {
        state.withLock { state in
            state.isClosed = true
            state.hasEnded = true
        }
        newsTeller.yield()
    }
}

package final class PlayedAgentTerminals: HostTerminals {
    package let terminal = FakeTerminal()
    package let attached = Mutex<[TerminalAttachParams]>([])
    package let resized = Mutex<[TerminalSize]>([])
    package let running = Mutex<[TerminalSessionInfo]>([])
    package let signals = Mutex<[TerminalSignalParams]>([])
    package let pasted = Mutex<[TerminalSessionID: [[UInt8]]]>([:])
    private let direct = DirectTerminals()

    package init() {}

    package func source(of session: TerminalSessionID) -> (any TerminalSource)? { terminal }

    package func open(_ params: TerminalOpenParams) async throws(HostError) -> TerminalLaunch {
        try await direct.open(params)
    }

    package func attach(_ params: TerminalAttachParams, input: InboundStream) async throws(HostError)
        -> any TerminalFeed
    {
        attached.withLock { $0.append(params) }
        throw .notFound
    }

    package func resize(_ params: TerminalResizeParams) async throws(HostError) {
        resized.withLock { $0.append(params.size) }
    }

    package func close(_ session: TerminalSessionID) async throws(HostError) {
        guard isRunning(session) else { throw .notFound }
        running.withLock { $0.removeAll { $0.sessionId == session } }
    }

    package func list() async -> [TerminalSessionInfo] { running.withLock { $0 } }

    package func signal(_ params: TerminalSignalParams) async throws(HostError) {
        guard isRunning(params.sessionId) else { throw .notFound }
        signals.withLock { $0.append(params) }
    }

    private func isRunning(_ session: TerminalSessionID) -> Bool {
        running.withLock { $0.contains { $0.sessionId == session } }
    }

    package func foreground(of session: TerminalSessionID) async throws(HostError) -> TerminalForeground {
        throw .notFound
    }

    package func paste(_ bytes: [UInt8], named name: String, into session: TerminalSessionID) async throws(HostError)
        -> String
    {
        guard isRunning(session) else { throw .notFound }
        pasted.withLock { $0[session, default: []].append(bytes) }
        return "/sessions/\(session)/\(PastedFileName.clean(name))"
    }
}
