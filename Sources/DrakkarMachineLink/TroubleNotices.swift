import DrakkarModel
import DrakkarProtocol
import Foundation

/// The troubles each server's standing `machine` notices tell, as its host posts and dismisses them.
final class TroubleNotices {
    private struct Told {
        var trouble: MachineTrouble
        var agent: AgentKind
    }

    private var known: [String: [UUID: Told]] = [:]
    private var signedOutAt: [String: [AgentKind: Date]] = [:]

    /// - Returns: The troubles that stand now.
    func changed(of name: String, posted: [HostNotice], dismissed: [HostNotice]) -> Set<MachineTrouble> {
        var notices = known[name] ?? [:]
        for notice in dismissed { notices[notice.id] = nil }
        note(posted, of: name, into: &notices)
        known[name] = notices
        return Set(notices.values.map(\.trouble))
    }

    /// Takes every notice standing on the server: the feed tells only of what comes after the place this Mac read
    /// up to.
    ///
    /// - Returns: The troubles that stand now.
    func read(_ standing: [HostNotice], of name: String) -> Set<MachineTrouble> {
        var notices: [UUID: Told] = [:]
        note(standing, of: name, into: &notices)
        known[name] = notices
        return Set(notices.values.map(\.trouble))
    }

    private func note(_ posted: [HostNotice], of name: String, into notices: inout [UUID: Told]) {
        for notice in posted where notice.kind == .machine {
            guard let trouble = notice.trouble else { continue }
            // swiftlint:disable:next default_agent_fallback - a notice of an older host names no agent
            let agent = notice.agent ?? .impliedAgent
            notices[notice.id] = Told(trouble: trouble, agent: agent)
            if trouble == .agentLogin { signedOutAt[name, default: [:]][agent] = notice.at.date }
        }
    }

    func signedOut(_ name: String, _ agent: AgentKind) -> Date? {
        signedOutAt[name]?[agent]
    }

    func signedOutNow(_ name: String) -> Set<AgentKind> {
        Set((known[name] ?? [:]).values.filter { $0.trouble == .agentLogin }.map(\.agent))
    }

    /// The host itself drops a lost sign-in only at the end of a turn, which an agent waiting for one never starts.
    func signedIn(_ name: String, _ agent: AgentKind) -> [UUID] {
        let ended = (known[name] ?? [:]).filter { $0.value.trouble == .agentLogin && $0.value.agent == agent }.map(
            \.key
        )
        for id in ended { known[name]?[id] = nil }
        return ended
    }

    func troubles(of name: String) -> Set<MachineTrouble> {
        Set((known[name] ?? [:]).values.map(\.trouble))
    }

    func forget(_ name: String) {
        known[name] = nil
        signedOutAt[name] = nil
    }

    func renamed(_ name: String, to new: String) {
        if let notices = known.removeValue(forKey: name) { known[new] = notices }
        if let at = signedOutAt.removeValue(forKey: name) { signedOutAt[new] = at }
    }
}
