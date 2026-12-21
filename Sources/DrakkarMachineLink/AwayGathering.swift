import DrakkarModel
import DrakkarProtocol
import DrakkarState
import Foundation

/// What the servers did while this Mac was away: the servers that come back together make one row of the bell and
/// one notice.
final class AwayGathering {
    private struct Away {
        var machine: String
        var summary: NoticeSummary
        var since: Date
    }

    private var away: [Away] = []
    private var gathering: Task<Void, Never>?
    /// When each server was last seen before it answered this time, by name: what it did since is what this Mac
    /// missed.
    private var lastSeen: [String: Date] = [:]
    private let bell: MachineBell
    private let wait: Duration
    private let notify: (AwaySummary) -> Void

    init(bell: MachineBell, wait: Duration, notify: @escaping (AwaySummary) -> Void) {
        self.bell = bell
        self.wait = wait
        self.notify = notify
    }

    func answered(_ name: String, lastSeen: Date) {
        self.lastSeen[name] = lastSeen
    }

    func cameBack(_ name: String, _ summary: NoticeSummary, savedLastSeen: Date?) {
        away.removeAll { $0.machine == name }
        away.append(Away(machine: name, summary: summary, since: lastSeen[name] ?? savedLastSeen ?? Date()))
        guard gathering == nil else { return }
        gathering = Task { [weak self, wait] in
            try? await Task.sleep(for: wait)
            self?.tell()
        }
    }

    private func tell() {
        gathering = nil
        let summaries = away
        away = []
        let since = summaries.map(\.since).min() ?? Date()
        guard let summary = AwaySummary(summaries.map { ($0.machine, $0.summary) }, since: since) else { return }
        bell.cameBack(summary)
        notify(summary)
    }

    func forget(_ name: String) {
        lastSeen[name] = nil
    }

    func renamed(_ name: String, to new: String) {
        if let seen = lastSeen.removeValue(forKey: name) { lastSeen[new] = seen }
        for index in away.indices where away[index].machine == name { away[index].machine = new }
    }
}
