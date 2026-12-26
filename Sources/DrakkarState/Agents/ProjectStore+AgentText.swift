import DrakkarModel
import Foundation

extension ProjectStore {
    /// Hands the agent in `pane` a text of Drakkar's its own way, or has `type` type it for an agent that takes it so.
    ///
    /// - Returns: False when the agent did not get it.
    package func give(_ text: String, to pane: PaneModel, typing type: () -> Bool) async -> Bool {
        guard pane.kind.definition?.takesTypedText == false else { return type() }
        return await app?.agentRunsApp.hand(text, to: pane) ?? false
    }

    package func tellTextNotGiven(to pane: PaneModel) {
        let agent = pane.kind.displayName
        notice = .failure(
            title: "Not sent",
            detail: "\(agent) did not take the text. Send it again once its tab works."
        )
    }
}
