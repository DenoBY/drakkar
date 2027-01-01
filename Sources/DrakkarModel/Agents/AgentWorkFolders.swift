#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

package struct AgentWorkFolders: Sendable, Hashable {
    private static let mostKept = 64

    private var own: [String] = []
    private var ofSubagents: [String: [String]] = [:]
    private var stopped: Set<String> = []

    package init() {}

    package var all: Set<String> { ofSubagents.values.reduce(into: Set(own)) { $0.formUnion($1) } }

    package static func anyLies(_ folders: Set<String>, in copy: URL, outside nested: [String]) -> Bool {
        guard !folders.isEmpty else { return false }
        let key = PathKey.normalized(copy)
        let inside = folders.filter { PathKey.isWithin($0, key) }
        guard !inside.isEmpty else { return false }
        let others = nested.map { PathKey.joined(key, $0) }
        return inside.contains { folder in !others.contains { PathKey.isWithin(folder, $0) } }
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
        default: own = Self.adding(event.workFolders, to: own)
        }
    }

    mutating func interrupt(in background: AgentBackground) {
        own = []
        ofSubagents = ofSubagents.filter { background.outlivesTurn($0.key) }
    }

    private mutating func endTurn(with work: BackgroundWork?) {
        own = []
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
            guard event.workFolders != nil, !stopped.contains(id) else { return }
            ofSubagents[id] = Self.adding(event.workFolders, to: ofSubagents[id] ?? [])
        }
    }

    private mutating func stop(_ id: String) {
        ofSubagents[id] = nil
        stopped.insert(id)
    }

    private static func goesOn(_ id: String, in work: BackgroundWork) -> Bool {
        work.agentsInFlight.contains(id) && work.delivered?.contains(id) != true
    }

    private static func adding(_ folders: [String]?, to kept: [String]) -> [String] {
        guard let folders, !folders.isEmpty else { return kept }
        return (kept.filter { !folders.contains($0) } + folders).suffix(mostKept)
    }
}
