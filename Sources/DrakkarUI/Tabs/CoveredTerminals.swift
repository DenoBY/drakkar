import DrakkarState
import DrakkarTerminal
import Foundation

final class CoveredTerminals {
    private struct Redraw {
        let number: Int
        let waiting: Task<Void, Never>
    }

    private let covers: TerminalCovers
    private var grids: [UUID: TerminalGridSize] = [:]
    private var redraws: [UUID: Redraw] = [:]

    init(covers: TerminalCovers) {
        self.covers = covers
    }

    var shown: [String: TerminalCover] { covers.shown }

    func cover(of pane: UUID) -> TerminalCover? { shown[Self.agent(in: pane)] }

    private static func agent(in pane: UUID) -> String { pane.uuidString.lowercased() }

    func isHeld(_ pane: UUID) -> Bool { grids[pane] != nil }

    func hold(_ grid: TerminalGridSize?, of pane: UUID, in view: TerminalView?) {
        grids[pane] = grid
        covers.sizeChanged(ofAgent: Self.agent(in: pane), isHeld: grid != nil)
        view?.holdGrid(grid)
    }

    func adopt(_ view: TerminalView, of pane: UUID) {
        if let grid = grids[pane] { view.holdGrid(grid) }
        guard cover(of: pane) != nil else { return }
        keepKeys(from: view, of: pane)
    }

    func forget(_ pane: UUID) {
        grids[pane] = nil
        redraws.removeValue(forKey: pane)?.waiting.cancel()
    }

    func show(_ covers: [String: TerminalCover], on view: TerminalView, of pane: UUID, isOnServer: Bool) {
        guard let cover = covers[Self.agent(in: pane)] else {
            view.onCoveredPress = nil
            redraws.removeValue(forKey: pane)?.waiting.cancel()
            return
        }
        keepKeys(from: view, of: pane)
        guard case .redrawing(let number) = cover.stage else {
            redraws.removeValue(forKey: pane)?.waiting.cancel()
            return
        }
        guard redraws[pane]?.number != number else { return }
        redraws[pane]?.waiting.cancel()
        if isOnServer { view.expectRedraw() }
        let waiting = Task { [weak view, covers = self.covers] in
            await view?.redrawn()
            if !Task.isCancelled { covers.drawn(number, agent: Self.agent(in: pane)) }
        }
        redraws[pane] = Redraw(number: number, waiting: waiting)
    }

    private func keepKeys(from view: TerminalView, of pane: UUID) {
        guard view.onCoveredPress == nil else { return }
        view.onCoveredPress = { [weak self, weak view] in
            if let view { self?.takeBack(view, of: pane) }
        }
    }

    func takeBack(_ view: TerminalView, of pane: UUID) {
        guard cover(of: pane)?.stage == .controlled else { return }
        hold(nil, of: pane, in: view)
        let grid = view.gridSize.map { TerminalGrid(columns: $0.columns, rows: $0.rows) }
        covers.takeBack(agent: Self.agent(in: pane), size: grid)
    }
}
