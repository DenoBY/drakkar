import DrakkarCore
import DrakkarModel
import Foundation

/// A language server's start until it is ready, which the corner of the status bar shows as an activity.
struct ServerStart {
    /// The serial of the server that starts: a report of an older one under the same key leaves it alone.
    var serial: Int
    var state: LanguageServerState
    /// `nil` until the start runs past ``FileLanguageServers/serverStartQuiet`` or tells its progress.
    var activity: ActivityHandle?
    var quietWait: Task<Void, Never>?
}

/// What the corner says of a server's start: `intelephense · Indexing workspace`, `3/120 files` and its share.
struct ServerStartWords: Equatable {
    var title: String
    var detail: String
    var progress: ActivityProgress?

    init(state: LanguageServerState, name: String) {
        guard case .indexing(let percent, let work, let message) = state else {
            title = "\(name) · Starting"
            detail = ""
            progress = nil
            return
        }
        title = "\(name) · \(work.isEmpty ? "Indexing" : work)"
        detail = message == work ? "" : message
        progress = percent.map { .share(Double($0) / 100) }
    }
}

extension FileLanguageServers {
    /// Follows a server from its start until it is ready, in the corner of the status bar.
    ///
    /// A start that tells its progress shows at once, past the corner's threshold; a silent one only once it ran
    /// past ``serverStartQuiet``. `serial` names the server that reported `state`: a start ends with its own server's
    /// end or a newer server's start, never with the late report of a server before it.
    func followServerStart(_ key: LanguageServerKey, serial: Int, state: LanguageServerState) {
        switch state {
        case .starting:
            if let start = serverStarts[key], start.serial >= serial { return }
            endServerStarts { $0 == key }
            guard serversAllowed, project != nil else { return }
            serverStarts[key] = ServerStart(serial: serial, state: state)
            waitOutQuietStart(of: key, serial: serial)
        case .indexing:
            guard var start = serverStarts[key], start.serial == serial else { return }
            start.state = state
            serverStarts[key] = start
            if start.activity != nil || state.tellsProgress { showServerStart(key) }
        case .ready, .failed, .notInstalled:
            serverStartEnded(key, serial: serial)
        }
    }

    /// Ends the start under `key` when it is of the server `serial` or of one before it.
    func serverStartEnded(_ key: LanguageServerKey, serial: Int) {
        guard let start = serverStarts[key], start.serial <= serial else { return }
        endServerStarts { $0 == key }
    }

    /// Ends the starts of the servers `ends` picks, as their servers stop.
    func endServerStarts(where ends: (LanguageServerKey) -> Bool) {
        for (key, start) in serverStarts where ends(key) {
            start.quietWait?.cancel()
            start.activity?.end()
            serverStarts[key] = nil
        }
    }

    /// The short name of the server of `language`, as `executable` is its program, for the words of its start.
    func nameServer(_ executable: String, of language: String) -> String {
        let name = Self.shortName(executable)
        serverNames[language] = name
        return name
    }

    private func waitOutQuietStart(of key: LanguageServerKey, serial: Int) {
        let quiet = serverStartQuiet
        guard quiet > .zero else { return showServerStart(key) }
        serverStarts[key]?.quietWait = Task { [weak self] in
            try? await Task.sleep(for: quiet)
            guard !Task.isCancelled, let self, self.serverStarts[key]?.serial == serial else { return }
            self.showServerStart(key)
        }
    }

    /// Begins the activity of a start, or brings its words up to date.
    private func showServerStart(_ key: LanguageServerKey) {
        guard var start = serverStarts[key] else { return }
        start.quietWait?.cancel()
        start.quietWait = nil
        let words = ServerStartWords(state: start.state, name: serverNames[key.language] ?? key.language)
        if let activity = start.activity {
            activity.update { activity in
                activity.title = words.title
                activity.detail = words.detail
                activity.progress = words.progress
            }
        } else {
            guard let project, let app = project.windowApp?.activitiesApp else { return }
            start.activity = app.activities.begin(
                words.title,
                on: project.activityMachine(in: app),
                place: project.project.name,
                detail: words.detail,
                progress: words.progress,
                by: .automatic,
                afterQuit: .catchesUpOnLaunch,
                asksBeforeQuit: false
            )
        }
        serverStarts[key] = start
    }
}

extension LanguageServerState {
    /// True for indexing the server tells something of: a share, what it does or how far it got.
    fileprivate var tellsProgress: Bool {
        guard case .indexing(let percent, let title, let message) = self else { return false }
        return percent != nil || !title.isEmpty || !message.isEmpty
    }
}
