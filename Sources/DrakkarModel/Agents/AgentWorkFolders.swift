#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

package struct AgentWorkFolders: Sendable, Hashable {
    private static let mostKept = 64

    private var own: [String: Int] = [:]
    private var handedOver: [String: Int] = [:]
    private var ofSubagents: [String: [String]] = [:]
    private var stopped: Set<String> = []

    package init() {}

    package var isEmpty: Bool { own.isEmpty && ofSubagents.isEmpty }

    package func work(in copy: URL, outside nested: [String]) -> Bool {
        guard !isEmpty else { return false }
        let key = PathKey.normalized(copy)
        let others = nested.map { PathKey.joined(key, $0) }
        func holds(_ folder: String) -> Bool {
            PathKey.isWithin(folder, key) && !others.contains { PathKey.isWithin(folder, $0) }
        }
        if ofSubagents.values.contains(where: { $0.contains(where: holds) }) { return true }
        guard let last = own.filter({ holds($0.key) }).values.max() else { return false }
        return !handedOver.contains { $0.value > last && holds($0.key) }
    }

    mutating func follow(_ event: AgentEvent, in background: AgentBackground) {
        if let id = event.subagentID {
            follow(event, ofSubagent: id)
            return
        }
        switch event.kind {
        case .sessionEnded: self = AgentWorkFolders()
        case .promptSubmitted(by: .user, _, _): interrupt(in: background)
        case .turnEnded, .turnFailed, .limitReached: endTurn(with: event.work)
        case .helperLaunched(let launch) where launch.run == .finished: launch.subagent.map { stop($0) }
        default: event.workFolders?.forEach { noteOwn($0) }
        }
    }

    mutating func interrupt(in background: AgentBackground) {
        dropOwn()
        ofSubagents = ofSubagents.filter { background.outlivesTurn($0.key) }
    }

    private mutating func endTurn(with work: BackgroundWork?) {
        dropOwn()
        guard let work, !work.tasks.values.contains(where: { $0.kind == .workflow }) else { return }
        ofSubagents = ofSubagents.filter { Self.goesOn($0.key, in: work) }
    }

    private mutating func follow(_ event: AgentEvent, ofSubagent id: String) {
        switch event.kind {
        case .subagentStarted:
            stopped.remove(id)
        case .subagentEnded(let work, _):
            if work.map({ Self.goesOn(id, in: $0) }) != true { stop(id) }
        case .turnFailed, .limitReached:
            stop(id)
        default:
            guard let folders = event.workFolders, !stopped.contains(id) else { return }
            let kept = ofSubagents[id] ?? []
            ofSubagents[id] = (kept + folders.filter { !kept.contains($0) }).suffix(Self.mostKept)
            folders.forEach { handOver($0) }
        }
    }

    private mutating func stop(_ id: String) {
        ofSubagents[id] = nil
        stopped.insert(id)
    }

    private static func goesOn(_ id: String, in work: BackgroundWork) -> Bool {
        work.agentsInFlight.contains(id) && work.delivered?.contains(id) != true
    }

    private mutating func dropOwn() {
        own = [:]
        handedOver = [:]
    }

    private mutating func noteOwn(_ folder: String) {
        let newest = handedOver.values.max() ?? 0
        guard own[folder].map({ $0 < newest }) ?? true else { return }
        own[folder] = newest + 1
        if own.count > Self.mostKept, let oldest = Self.oldest(of: own, but: folder) { own[oldest] = nil }
    }

    private mutating func handOver(_ folder: String) {
        guard let newest = own.values.max(), handedOver[folder].map({ $0 < newest }) ?? true else { return }
        handedOver[folder] = newest + 1
        guard handedOver.count > Self.mostKept, let oldest = Self.oldest(of: handedOver, but: folder),
            let order = handedOver.removeValue(forKey: oldest)
        else { return }
        own = own.filter { $0.value > order }
    }

    private static func oldest(of folders: [String: Int], but latest: String) -> String? {
        folders.filter { $0.key != latest }.min { ($0.value, $0.key) < ($1.value, $1.key) }?.key
    }
}
