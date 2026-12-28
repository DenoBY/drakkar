import DrakkarHost
import DrakkarProtocol
import DrakkarTerminal
import DrakkarUI
import Foundation
import Synchronization

protocol PaneSurfaces: AnyObject {
    func existingTerminal(for paneID: UUID) -> TerminalView?
    func holdGrid(_ grid: TerminalGridSize?, ofPane id: UUID)
}

extension TerminalPool: PaneSurfaces {}

final class PaneTerminalSources {
    weak var panes: (any PaneSurfaces)?

    nonisolated func source(of session: TerminalSessionID) -> (any TerminalSource)? {
        UUID(uuidString: session.rawValue).map { PaneTerminalSource(pane: $0, sources: self) }
    }

    fileprivate func openCopy(of pane: UUID) -> (any TerminalCopy)? {
        guard let view = panes?.existingTerminal(for: pane), !view.processExited else { return nil }
        view.start(grid: Self.gridWithoutWindow)
        guard let tap = view.openTap() else { return nil }
        return PaneTerminalCopy(tap: tap) { [weak view] in view?.closeTap(tap) }
    }

    private static let gridWithoutWindow = TerminalGridSize(columns: 80, rows: 24)
}

private nonisolated struct PaneTerminalSource: TerminalSource {
    let pane: UUID
    let sources: PaneTerminalSources

    func openCopy() async -> (any TerminalCopy)? {
        await withCheckedContinuation { continuation in
            inOrder { continuation.resume(returning: $0.openCopy(of: $1)) }
        }
    }

    func write(_ bytes: [UInt8]) {
        inOrder { $0.panes?.existingTerminal(for: $1)?.write(bytes) }
    }

    func hold(_ size: TerminalSize?) {
        let grid = size.map { TerminalGridSize(columns: Int($0.cols), rows: Int($0.rows)) }
        inOrder { $0.panes?.holdGrid(grid, ofPane: $1) }
    }

    private func inOrder(_ work: @escaping @MainActor @Sendable (PaneTerminalSources, UUID) -> Void) {
        DispatchQueue.main.async { [pane, sources] in
            MainActor.assumeIsolated { work(sources, pane) }
        }
    }
}

private nonisolated final class PaneTerminalCopy: TerminalCopy {
    private let tap: TerminalTap
    private let end: @MainActor @Sendable () -> Void
    private let isClosed = Atomic(false)

    init(tap: TerminalTap, end: @escaping @MainActor @Sendable () -> Void) {
        self.tap = tap
        self.end = end
    }

    func next() async -> TerminalPiece? {
        guard let piece = await tap.next(), !isClosed.load(ordering: .relaxed) else { return nil }
        return TerminalPiece(piece)
    }

    func requestSnapshot(_ scope: TerminalSnapshotScope) {
        tap.requestSnapshot(scope == .screen ? .screen : .scrollback)
    }

    func close() {
        isClosed.store(true, ordering: .relaxed)
        Task { @MainActor [end] in end() }
    }
}

nonisolated extension TerminalPiece {
    fileprivate init(_ piece: TerminalTap.Piece) {
        self =
            switch piece {
            case .snapshot(let scope, let bytes, let grid):
                .snapshot(scope == .screen ? .screen : .scrollback, bytes, TerminalSize(grid))
            case .output(let bytes): .output(bytes)
            case .resized(let grid): .resized(TerminalSize(grid))
            }
    }
}

nonisolated extension TerminalSize {
    fileprivate init(_ grid: TerminalGridSize) {
        self.init(cols: UInt16(clamping: grid.columns), rows: UInt16(clamping: grid.rows))
    }
}
