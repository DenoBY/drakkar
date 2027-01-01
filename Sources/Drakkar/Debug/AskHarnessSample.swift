#if DEBUG
import AppKit
import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarState
import DrakkarUI
import Foundation

/// The conversations the harnesses' Ask panel shows, about the fix-reattach workspace of the demo project, as the
/// approved draft has them.
@MainActor
enum AskHarnessSample {
    /// What the field holds in Review: a follow-up about the lines selected.
    static let reviewFollowUp =
        "Would this check still return a session from the old daemon after open() clears the cache?"
    /// What the field holds in the editor.
    static let editorFollowUp = "And close() — does it leave the helper running?"

    /// The harnesses' Ask on this Mac's host: it keeps conversations, and a question gets the start of an answer
    /// that never ends, its agent reading files.
    static var parts: AskParts {
        AskParts(agents: [.claude: Agent()], environment: { [:] })
    }

    /// Writes the start of an answer, reads a file and waits until stopped.
    nonisolated private struct Agent: AgentAskRunning {
        func ask(_ request: AgentAskRequest) -> AsyncThrowingStream<AgentHeadlessEvent, any Error> {
            AsyncThrowingStream { continuation in
                let task = Task {
                    continuation.yield(.started(sessionID: request.session.id))
                    for piece in AskHarnessSample.runningAnswer {
                        try? await Task.sleep(for: .seconds(0.15))
                        continuation.yield(.textDelta(piece))
                    }
                    continuation.yield(.readingFiles)
                    try? await Task.sleep(for: .seconds(3600))
                    continuation.finish()
                }
                request.stop?.whenStopped { task.cancel() }
                continuation.onTermination = { _ in task.cancel() }
            }
        }
    }

    /// The pieces of the answer the harnesses' agent writes before it reads.
    nonisolated static let runningAnswer = [
        "Yes, for one call. `open()` clears `_attached`, ",
        "but a `Session` taken before the drop keeps its own `DaemonClient` ",
        "(`daemon/session.py:6`), so a caller holding one still talks to the old daemon.\n\n",
        "Checking whether anything hands those sessions",
    ]

    /// Keeps `conversations` on this Mac's host before the project opens: its Ask reads them at first use.
    static func keep(_ conversations: [AskConversation], project: URL, client: HostClient) async {
        let ask = HostAsk(client: client)
        for conversation in conversations {
            try? await ask.save(conversation, project: PathKey.normalized(project))
        }
    }

    /// Review's conversation: two questions about daemon/conn.py and their answers.
    static func review(copy: URL) -> AskConversation {
        AskConversation(
            sessionID: "3f0c6a52-6d1e-4b8a-9c2f-5a7e1b9d0c41",
            agent: .claude,
            copy: copy.path(percentEncoded: false),
            title: "Who clears _attached when the ssh master drops?",
            places: ["daemon/conn.py"],
            messages: [
                AskMessage(
                    question: "Who clears `_attached` when the ssh master drops?",
                    chips: [AskChip(path: "daemon/conn.py", lines: 43...44)],
                    answer: """
                        Nobody yet. `_attached` is filled in `attach()` (`daemon/conn.py:52–55`) and never emptied: \
                        `close()` (`daemon/conn.py:58`) does nothing, because sessions keep running on the host.

                        After a drop, `open()` makes a new `DaemonClient`, but the cached `Session` objects still talk \
                        to the old one, so the first call on them fails.

                        Simplest fix — drop the cache when the connection opens again:

                        ```python
                        def open(self) -> None:
                            ...
                            self._attached.clear()
                        ```
                        """
                ),
                AskMessage(
                    question: "Is that covered by a test?",
                    answer: """
                        No. `tests/test_daemon.py:4–5` only checks the host name. A test for this would open, attach, \
                        drop the daemon and attach again, expecting a new session.
                        """
                ),
            ]
        )
    }

    static func longNames(copy: URL) -> AskConversation {
        AskConversation(
            sessionID: "5b1e7d90-3c64-4f2b-8e17-9a0d6c5f4e21",
            agent: .claude,
            copy: copy.path(percentEncoded: false),
            title: "What is this migration for?",
            messages: [
                AskMessage(
                    question: "What is this migration for?",
                    chips: [AskChip(path: "database/migrations/2026_11_23_100100_drop_old_fields_from_invoices.php")],
                    answer: """
                        It drops the fields nobody reads. What they held is moved first by \
                        `database/migrations/2026_11_23_100300_link_approved_invoices_to_their_documents.php`.
                        """
                )
            ]
        )
    }

    /// The question about the project asked with the terminals in front.
    static func project(copy: URL) -> AskConversation {
        AskConversation(
            sessionID: "8a2d4c1e-0b7f-4e3a-a6d5-2c9e8f1b7a30",
            agent: .claude,
            copy: copy.path(percentEncoded: false),
            title: "Where do we reconnect to ssh?",
            messages: [
                AskMessage(
                    question: "Where do we reconnect to ssh?",
                    answer: """
                        Nowhere yet. The ssh process starts once in `open()` (`daemon/conn.py:46–49`) and nothing \
                        restarts it: `attach()` (`daemon/conn.py:51–56`) keeps calling the old `DaemonClient` after \
                        the master dropped.

                        The natural place is `attach()`: catch the dropped connection, call `open()` again and retry \
                        once — what the review note on `daemon/conn.py:53` asks for. Sessions hold their client in \
                        `daemon/session.py:6`, so they need the new one too.
                        """
                )
            ]
        )
    }

    /// The editor's conversation: why `open()` pipes a helper.
    static func editor(copy: URL) -> AskConversation {
        AskConversation(
            sessionID: "c51e9b07-2a4f-4d6c-8e13-7b0a9f2d5e68",
            agent: .claude,
            copy: copy.path(percentEncoded: false),
            title: "Why does open() pipe a Python helper over ssh?",
            places: ["daemon/conn.py"],
            messages: [
                AskMessage(
                    question: "Why does `open()` pipe a Python helper over ssh instead of running a daemon there?",
                    chips: [AskChip(path: "daemon/conn.py", lines: 45...47)],
                    answer: """
                        From the history: `daemon/conn.py:45–47` came in with the first commit “Add the files” and \
                        hasn't changed on `main` since.

                        The helper (`daemon/helper.py:1–2`) goes over stdin, so nothing has to be installed on the \
                        host — the likely reason. The cost: every `open()` starts a fresh Python, and nothing survives \
                        a dropped connection. The workspace `fix-reattach` replaces it with `drakkar-daemon --stdio`.
                        """
                )
            ]
        )
    }

    /// Shows the Ask panel of `project` with `text` typed in its field, the keyboard there.
    static func showPanel(of project: ProjectStore, typing text: String?) async {
        project.viewState.isAskPanelShown = true
        try? await Task.sleep(for: .seconds(0.6))
        guard let window = NSApp.windows.first(where: { $0.windowController is ProjectWindowController }),
            let panel = views(of: AskPanelView.self, in: window.contentView).first
        else { return }
        panel.focusInput()
        guard let text,
            let field = views(of: NSTextView.self, in: panel).first(where: { $0.accessibilityLabel() == "Question" })
        else { return }
        field.insertText(text, replacementRange: field.selectedRange())
    }
}
#endif
