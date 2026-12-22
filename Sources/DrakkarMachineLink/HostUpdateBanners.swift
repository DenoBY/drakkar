import DrakkarModel
import DrakkarRemote
import DrakkarState
import Foundation

/// The updates of the servers' hosts under way: each shows in the corner of the status bar while it runs, and the
/// server's panel names the versions it goes between.
final class HostUpdateBanners {
    /// The version each server's host ran before the update under way, by name: the host tells none meanwhile.
    private var updatingFrom: [String: String] = [:]
    private var shown: [String: ActivityHandle] = [:]
    private weak var activities: ActivityCenter?
    private let build: String

    init(activities: ActivityCenter?, build: String) {
        self.activities = activities
        self.build = build
    }

    func show(of name: String, status: RemoteHostClient.Status, hostBuild: String?) {
        guard case .updating = status else {
            shown.removeValue(forKey: name)?.end()
            return
        }
        guard shown[name] == nil, let activities else { return }
        let from = updatingFrom[name] ?? hostBuild.map(Self.version(ofBuild:))
        let to = Self.version(ofBuild: build)
        shown[name] = activities.begin(
            "Updating Drakkar on \(name)",
            on: .server(name),
            detail: (from.map { "\($0) → \(to)" } ?? to) + " · agents keep running",
            by: .automatic,
            afterQuit: .resumesOnLaunch
        )
    }

    func began(of name: String, hostBuild: String?) {
        guard updatingFrom[name] == nil else { return }
        updatingFrom[name] = hostBuild.map(Self.version(ofBuild:))
    }

    func cameOnline(_ name: String) {
        updatingFrom[name] = nil
    }

    func update(of name: String, hostBuild: String?) -> HostUpdate {
        let from = updatingFrom[name] ?? hostBuild.map(Self.version(ofBuild:)) ?? ""
        return HostUpdate(from: from, to: Self.version(ofBuild: build), share: nil)
    }

    func forget(_ name: String) {
        updatingFrom[name] = nil
        shown.removeValue(forKey: name)?.end()
    }

    func renamed(_ name: String, to new: String) {
        if let from = updatingFrom.removeValue(forKey: name) { updatingFrom[new] = from }
        guard let update = shown.removeValue(forKey: name) else { return }
        update.update { activity in
            activity.title = "Updating Drakkar on \(new)"
            activity.machine = .server(new)
        }
        shown[new] = update
    }

    /// `0.1.0` of the build `0.1.0 (1842)`, as the update's banner names it.
    static func version(ofBuild build: String) -> String {
        build.split(separator: " ").first.map(String.init) ?? build
    }
}
