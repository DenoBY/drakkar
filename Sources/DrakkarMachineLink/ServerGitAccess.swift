import DrakkarProtocol
import DrakkarState
import Foundation

/// What each server's git has and reaches, as last read: its key, the commits' name and email, the hostings and the
/// origins of the projects placed there.
final class ServerGitAccess {
    private var statuses: [String: GitAccessStatus] = [:]
    /// How each server's git reaches each hosting, by the server's name and the hosting, as Check access last found.
    private var hostings: [String: [String: GitHosting.Access]] = [:]
    /// The origins of projects placed on each server that its git does not reach, by name, in their order.
    private var deniedOrigins: [String: [String]] = [:]

    func hasKey(_ name: String) -> Bool {
        statuses[name]?.key != nil
    }

    func read(_ status: GitAccessStatus?, of name: String) {
        statuses[name] = status
    }

    /// - Returns: False when nothing is read of the server's git yet, so the identity has nowhere to go.
    func noteIdentity(_ identity: GitIdentity, of name: String) -> Bool {
        guard var status = statuses[name] else { return false }
        status.identity = identity
        statuses[name] = status
        return true
    }

    /// Takes what a Check access found of a hosting: one the server now reaches takes the projects there off
    /// `no access to origin`.
    func noteAccess(_ name: String, _ hosting: String, _ access: GitHosting.Access) {
        hostings[name, default: [:]][hosting] = access
        if case .fetchAndPush = access { deniedOrigins[name]?.removeAll { GitHostings.host(of: $0) == hosting } }
    }

    func accessChecked(of name: String) -> [String: GitHosting.Access] {
        hostings[name] ?? [:]
    }

    func notePlaced(_ found: [(origin: String, access: GitRemoteAccess)], of name: String) {
        for (origin, access) in found {
            if let hosting = GitHostings.host(of: origin) {
                hostings[name, default: [:]][hosting] = GitHostings.access(access)
            }
        }
        // Only a refusal: a hosting out of reach for a moment is not the key's fault.
        deniedOrigins[name] = found.compactMap { item in
            if case .denied = item.access { return item.origin }
            return nil
        }
    }

    /// Whether a project there has an origin the server's git does not reach: agents work, push and clone do not.
    func deniesAnOrigin(_ name: String) -> Bool {
        deniedOrigins[name]?.isEmpty == false
    }

    /// Puts what the server's git has into its panel: its key, or No key yet without; the hostings that refused it
    /// and the first origin of its places it does not reach, which the bell names; Commits as while it has a name and
    /// an email.
    func fill(_ detail: inout MachineDetail, of name: String) {
        guard let status = statuses[name] else { return }
        if status.key == nil {
            detail.git = .noKey
        } else {
            let refused = (hostings[name] ?? [:]).compactMap { hosting, access -> String? in
                if case .denied = access { hosting } else { nil }
            }
            detail.git = GitFacts(
                refused: refused.sorted(),
                unreachableOrigin: deniedOrigins[name]?.first.map(PlaceAdder.shown(origin:))
            )
        }
        if let name = status.identity.name, let email = status.identity.email {
            detail.commits = "\(name) · \(email)"
        }
    }

    func forget(_ name: String) {
        statuses[name] = nil
        hostings[name] = nil
        deniedOrigins[name] = nil
    }

    func renamed(_ name: String, to new: String) {
        if let status = statuses.removeValue(forKey: name) { statuses[new] = status }
        if let access = hostings.removeValue(forKey: name) { hostings[new] = access }
        if let denied = deniedOrigins.removeValue(forKey: name) { deniedOrigins[new] = denied }
    }
}
