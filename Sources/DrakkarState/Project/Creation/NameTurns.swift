/// The order the creations of one batch hold their `ws-N` in.
///
/// It is the order of their requests, whatever order the checks before it end in; the checks and the creations
/// still run side by side.
package final class NameTurns {
    private var next = 0
    private var passed: Set<Int> = []
    private var waiting: [Int: CheckedContinuation<Void, Never>] = [:]

    func turn(_ index: Int) -> NameTurn {
        NameTurn(turns: self, index: index)
    }

    fileprivate func wait(for index: Int) async {
        guard index > next else { return }
        await withCheckedContinuation { waiting[index] = $0 }
    }

    /// Ends the turn at `index`, whether its creation held a name or ended before; a second pass is ignored.
    fileprivate func pass(_ index: Int) {
        guard passed.insert(index).inserted else { return }
        while passed.contains(next) { next += 1 }
        waiting.removeValue(forKey: next)?.resume()
    }
}

package struct NameTurn {
    fileprivate let turns: NameTurns
    let index: Int

    /// Returns once the requests before this one have held their names or ended.
    func wait() async {
        await turns.wait(for: index)
    }

    func pass() {
        turns.pass(index)
    }
}
