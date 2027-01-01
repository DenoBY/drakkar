import DrakkarModel
import Foundation

extension ProjectStore {
    /// Hands the agent in `pane` a text of Drakkar's its own way, or has `type` type it for an agent that takes it so.
    ///
    /// - Returns: False when the agent did not get it.
    func give(_ text: String, to pane: PaneModel, typing type: () -> Bool) async -> Bool {
        guard pane.kind.definition?.takesTypedText == false else { return type() }
        return await app?.agentRunsApp.hand(text, to: pane) ?? false
    }
}
