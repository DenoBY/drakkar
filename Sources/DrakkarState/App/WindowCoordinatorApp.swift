import DrakkarModel
import Foundation

@MainActor
package protocol WindowCoordinatorApp: InboxOpeningApp {
    var hostTerminals: any HostLogTerminals { get }
    @discardableResult
    func open(_ folder: URL, in window: WindowModel?, focus: Bool) async -> ProjectStore?
}

extension AppStore: WindowCoordinatorApp {}
