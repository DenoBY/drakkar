import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The automation state files of a data folder that the app and this Mac's host both use, in the layout the Mac's
/// files have always had.
package struct SharedAutomationFiles: Sendable {
    /// The data folder.
    package let folder: URL

    package init(folder: URL) {
        self.folder = folder
    }

    /// Which agent saved which version through Drakkar's tools; the app and this Mac's host both write it, each change
    /// under its ``FileLock``.
    package var agentChanges: AutomationStateFile<AgentChanges> {
        AutomationStateFile(url: file("agent-changes.json"), versions: AgentChangesVersions.self, empty: AgentChanges())
    }

    /// The versions the scheduler told of, while no window was there to tell them.
    package var changeNotices: AutomationStateFile<AutomationChangeNotices> {
        AutomationStateFile(
            url: file("automation-change-notices.json"),
            versions: ChangeNoticesVersions.self,
            empty: AutomationChangeNotices()
        )
    }

    /// The versions the window told of itself: the scheduler's file has one writer.
    package var appChangeNotices: AutomationStateFile<AutomationChangeNotices> {
        AutomationStateFile(
            url: file("automation-app-change-notices.json"),
            versions: AppChangeNoticesVersions.self,
            empty: AutomationChangeNotices()
        )
    }

    private func file(_ name: String) -> URL {
        folder.appending(path: name, directoryHint: .notDirectory)
    }
}

/// The versions of `agent-changes.json`, which the app and this Mac's host both write.
package enum AgentChangesVersions: Int, DataFileVersions {
    case v1 = 1

    package static let kind = DataFileKind.userData

    package func upgraded(_ file: JSONValue) -> JSONValue? {
        switch self {
        case .v1: nil
        }
    }
}

/// The versions of `automation-change-notices.json`, which the app and this Mac's host both read.
package enum ChangeNoticesVersions: Int, DataFileVersions {
    case v1 = 1

    package static let kind = DataFileKind.cache

    package func upgraded(_ file: JSONValue) -> JSONValue? {
        switch self {
        case .v1: nil
        }
    }
}

/// The versions of `automation-app-change-notices.json`, which the app and this Mac's host both read.
package enum AppChangeNoticesVersions: Int, DataFileVersions {
    case v1 = 1

    package static let kind = DataFileKind.cache

    package func upgraded(_ file: JSONValue) -> JSONValue? {
        switch self {
        case .v1: nil
        }
    }
}
