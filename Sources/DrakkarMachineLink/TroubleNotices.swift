import DrakkarModel
import DrakkarProtocol
import Foundation

/// The troubles each server's standing `machine` notices tell, as its host posts and dismisses them.
final class TroubleNotices {
    private var known: [String: [UUID: MachineTrouble]] = [:]
    private var signedOutAt: [String: Date] = [:]

    /// - Returns: The troubles that stand now.
    func changed(of name: String, posted: [HostNotice], dismissed: [HostNotice]) -> Set<MachineTrouble> {
        var notices = known[name] ?? [:]
        for notice in dismissed { notices[notice.id] = nil }
        note(posted, of: name, into: &notices)
        known[name] = notices
        return Set(notices.values)
    }

    /// Takes every notice standing on the server: the feed tells only of what comes after the place this Mac read
    /// up to.
    ///
    /// - Returns: The troubles that stand now.
    func read(_ standing: [HostNotice], of name: String) -> Set<MachineTrouble> {
        var notices: [UUID: MachineTrouble] = [:]
        note(standing, of: name, into: &notices)
        known[name] = notices
        return Set(notices.values)
    }

    private func note(_ posted: [HostNotice], of name: String, into notices: inout [UUID: MachineTrouble]) {
        for notice in posted where notice.kind == .machine {
            if let trouble = notice.trouble { notices[notice.id] = trouble }
            if notice.trouble == .agentLogin { signedOutAt[name] = notice.at.date }
        }
    }

    func signedOut(_ name: String) -> Date? {
        signedOutAt[name]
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
