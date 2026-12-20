import DrakkarModel
import Foundation

/// Whether a project's language servers may run.
///
/// A server can run code from the repository it serves (rust-analyzer builds `build.rs`, tsserver
/// loads the plugins `tsconfig.json` names), so none starts before the user allows it once per
/// project.
package enum LanguageServerTrust: Sendable, Hashable {
    /// Start: kept in the project's preferences.
    case allowed
    /// Not asked yet, or allowed and then revoked: Files asks under the tabs.
    case undecided
    /// Not now: nothing runs and nothing asks until Drakkar starts again; a click on `· off` allows.
    case postponed
}

extension ProjectStore {
    /// Whether the project's language servers may run.
    package var languageServerTrust: LanguageServerTrust {
        if languageServersAllowed { return .allowed }
        let postponed = app?.preferencesApp.postponedLanguageServers.contains(PathKey.normalized(project.root)) ?? false
        return postponed ? .postponed : .undecided
    }

    /// Lets the project's language servers run, now and after a relaunch, in every copy of it
    /// (Start, or a click on `· off`); the tabs waiting for a server start one.
    package func allowLanguageServers() {
        app?.preferencesApp.postponedLanguageServers.remove(PathKey.normalized(project.root))
        guard !languageServersAllowed else { return }
        languageServersAllowed = true
        updatePreferences { $0.languageServersAllowed = true }
        files?.languages.startWaitingServers()
    }

    /// Answers the question with Not now: no server runs and the question is not asked again until
    /// Drakkar starts again.
    package func postponeLanguageServers() {
        guard !languageServersAllowed else { return }
        app?.preferencesApp.postponedLanguageServers.insert(PathKey.normalized(project.root))
    }

    /// Takes the permission back (Workspace settings › Revoke): the running servers stop, their
    /// tabs say `· off` and Files asks again.
    package func revokeLanguageServers() async {
        app?.preferencesApp.postponedLanguageServers.remove(PathKey.normalized(project.root))
        guard languageServersAllowed else { return }
        languageServersAllowed = false
        updatePreferences { $0.languageServersAllowed = false }
        await files?.languages.languageServersRevoked()
    }
}
