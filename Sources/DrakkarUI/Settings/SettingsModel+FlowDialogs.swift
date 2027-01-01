import DrakkarModel
import DrakkarState
import Foundation

extension SettingsModel {
    /// Whether a dialog of Settings is up; search and ⌘F wait for it.
    var isDialogShown: Bool {
        flowsPage.pendingDialog != nil || connectionsPage.dialog != nil || machines?.removing != nil
            || devices.removing != nil
    }

    /// What the dialogs of Settings › Flows do once answered, and the changes of a whole flow.
    var flowDialogs: FlowDialogActions {
        FlowDialogActions(flows: app.flows, state: flowsPage, flowsFolder: flowsFolder)
    }
}
