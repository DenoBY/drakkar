import DrakkarLocalFiles
import DrakkarModel
import Foundation

/// The files of this Mac's automations that only the Mac has.
///
/// They are the background program's lock and SSH's keys; the host keeps the rest (`DrakkarHost/Automations`), and
/// the files both use are `SharedAutomationFiles`.
struct MacAutomationFiles: Sendable {
    let folder: AppSupportFolder
}
