import DrakkarModel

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
