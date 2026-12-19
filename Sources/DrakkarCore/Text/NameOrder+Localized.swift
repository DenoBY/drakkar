import DrakkarModel
import Foundation

extension NameOrder {
    /// By the user's locale, whatever the case.
    package static let localized = NameOrder { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
}
