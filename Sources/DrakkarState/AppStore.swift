import DrakkarCore
import Observation

/// Root of the app state: open projects and their windows.
@Observable
package final class AppStore {
    package private(set) var projects: [Project] = []

    package init() {}
}
