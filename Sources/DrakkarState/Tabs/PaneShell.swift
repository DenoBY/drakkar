import DrakkarModel
import Foundation
import Observation

@Observable
package final class PaneShell {
    /// The command a shell runs, as the title the shell set for it reads; `nil` at its prompt.
    package private(set) var runningCommand: String?
    /// The agent an ``AgentRemedy`` typed in the shell is for: each command that ends here may have made it ready.
    @ObservationIgnored package var remediedAgent: AgentKind?
    /// When the shell last showed its prompt: the titles it sets right then are its prompt's, not a command's.
    @ObservationIgnored var promptShownAt: Date?
    /// True from a command's end until the shell sets its prompt's title.
    @ObservationIgnored private var awaitsPromptTitle = false
    /// The process the pane first saw a title from, and when.
    @ObservationIgnored var firstTitle: (generation: Int, date: Date)?

    /// How long after its first title a process is still starting.
    private static let startTitleWindow: TimeInterval = 2
    /// How long after the shell shows its prompt the titles it sets are the prompt's: a shell sets one or two of them
    /// at once, and the user types a command after.
    private static let promptTitleWindow: TimeInterval = 0.25

    /// Takes a title set by the pane's process `generation`.
    ///
    /// - Returns: Whether it tells of work in the shell. Titles a shell sets as it starts (its first prompt) come with
    ///   the start: a restored tab keeps the age it was saved with.
    func follow(title: String, of generation: Int, at now: Date) -> Bool {
        followCommand(titled: title, of: generation, at: now)
        guard let first = firstTitle, first.generation == generation else {
            firstTitle = (generation, now)
            return false
        }
        return now.timeIntervalSince(first.date) > Self.startTitleWindow
    }

    /// The shell's command ended: the shell shows its prompt again, and sets its title.
    func commandEnded(at now: Date = Date()) {
        promptShownAt = now
        awaitsPromptTitle = true
        if runningCommand != nil { runningCommand = nil }
    }

    /// Takes a title the shell set: the first one after its prompt, past the prompt's own, names the command it runs
    /// until the shell tells the command ended (``commandEnded(at:)``); the titles the program sets meanwhile do not.
    private func followCommand(titled title: String, of generation: Int, at now: Date) {
        // The process's first title comes with its first prompt.
        guard firstTitle?.generation == generation else {
            promptShownAt = now
            awaitsPromptTitle = false
            runningCommand = nil
            return
        }
        guard runningCommand == nil else { return }
        if awaitsPromptTitle {
            awaitsPromptTitle = false
            return
        }
        if let shown = promptShownAt, now.timeIntervalSince(shown) < Self.promptTitleWindow { return }
        let command = title.trimmingCharacters(in: .whitespacesAndNewlines)
        runningCommand = command.isEmpty ? nil : command
    }
}
