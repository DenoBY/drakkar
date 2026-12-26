#if DEBUG
    import DrakkarHost
    import DrakkarModel
    import Foundation

    /// Stands in for `codex queue`: what Drakkar hands a tab goes to `inbox`.
    package struct CodexQueue: ProcessRunner {
        let inbox: FakeInbox
        /// The pane of each session of a test.
        let panes: [String: String]
        private let support: TempFolder

        package init(inbox: FakeInbox, panes: [String: String]) throws {
            self.inbox = inbox
            self.panes = panes
            support = try TempFolder()
            for pane in panes.values {
                let program = URL(filePath: sockets.path(of: .program, ofPane: pane))
                try FileManager.default.createDirectory(
                    at: program.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try Data("/fake/codex".utf8).write(to: program)
            }
        }

        private var sockets: CodexSockets { CodexSockets(temporary: support.url, support: support.url) }

        package var adapter: CodexHostAdapter {
            CodexHostAdapter(
                folders: CodexFolders(root: support.url),
                sockets: sockets,
                dialer: NoCodexServer(),
                processes: self,
                program: { nil }
            )
        }

        package func run(_ request: ProcessRequest) async throws -> ProcessResult {
            let words = request.arguments
            guard words.first == "queue", let thread = words.firstIndex(of: "--thread").map({ words[$0 + 1] }),
                let pane = panes[thread], words.contains("unix://\(sockets.path(forPane: pane))"),
                let text = words.last?.dropFirst("--message=".count)
            else { return ProcessResult(status: 2) }
            let isTaken = inbox.take(String(text), for: AgentSeat(pane: pane, session: thread))
            return ProcessResult(status: isTaken ? 0 : 1)
        }

        package func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
            AsyncThrowingStream { $0.finish() }
        }
    }

    private struct NoCodexServer: CodexServerDialing {
        func connect(to path: String) async throws -> any CodexByteLink { throw CodexWireError.closed }
    }
#endif
