import DrakkarCore
import DrakkarModel
import Foundation

@MainActor
package protocol UpdateWindowApp: AnyObject {
    var settings: Settings { get }
    var activities: ActivityCenter { get }
    var shouldConfirmQuit: Bool { get }
    var busyPlaces: [BusyPlace] { get }
    var workingCopiesNote: String? { get }
    var hasAgentCopies: Bool { get }
    func refreshWorkingCopies(timeout: Duration) async
}

extension AppStore: UpdateWindowApp {}
