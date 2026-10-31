import AppKit
import DrakkarCore
import DrakkarServices
import DrakkarUI
import os

/// A window with one ``TranscriptView``: `DRAKKAR_HARNESS=transcript`.
///
/// Shows a real session from `~/.claude/projects`: `DRAKKAR_TRANSCRIPT=<path>`, or by default the
/// most recent one of a middling size. `DRAKKAR_TRANSCRIPT=board` shows the made-up conversation of
/// ``TranscriptBoardSample`` instead (`DRAKKAR_TRANSCRIPT_FIND=<text>` and
/// `DRAKKAR_TRANSCRIPT_UNFOLD=1` set up its find and fold states, `DRAKKAR_TRANSCRIPT_PROMPT=<n>` the
/// prompt it opens at). `DRAKKAR_TRANSCRIPT=wide` shows tables and code wider than a narrow window; with
/// `DRAKKAR_TRANSCRIPT_FIND=<text>` it also shows the first match, scrolling a table sideways to it.
/// `DRAKKAR_TRANSCRIPT_WIDTH=<points>` sets the width of the window. `DRAKKAR_TRANSCRIPT_SCROLL_X=<points>` scrolls
/// every table, code block and edit wider than the window sideways. `DRAKKAR_TRANSCRIPT_LIVE=1` feeds the file in
/// small chunks, as a live session grows; `DRAKKAR_TRANSCRIPT_REPEAT=<n>` shows its items `n` times
/// over, for a stress run. Keys: `/` find, `n` `N` matches, `[` `]` prompts,
/// `g` `G` start and end, `⌃O` unfold all.
final class TranscriptHarness: NSObject, NSWindowDelegate, NSSearchFieldDelegate, TranscriptViewDelegate {
    private let log = Logger(subsystem: "dev.drakkar", category: "session")
    private var window: NSWindow?
    private var transcript: TranscriptView?
    private let status = NSTextField(labelWithString: "")
    private let searchField = NSSearchField()
    private var keyMonitor: Any?
    private var feed: Task<Void, Never>?
    /// Shows the first match once the search finds it.
    private var showsFirstMatch = false

    /// Sessions smaller than this are too short to scroll; larger ones are kept for stress runs by path.
    nonisolated private static let sizeRange = 300_000...3_000_000
    private static let liveChunk = 16 * 1024

    /// Shows the harness window.
    static func open() -> TranscriptHarness {
        let harness = TranscriptHarness()
        harness.show()
        return harness
    }

    private func show() {
        let environment = ProcessInfo.processInfo.environment
        let source = environment["DRAKKAR_TRANSCRIPT"]
        let isBoard = source == "board"
        let isWide = source == "wide"
        let width = environment["DRAKKAR_TRANSCRIPT_WIDTH"].flatMap { Double($0) } ?? 885
        let transcript = TranscriptView(projectRoot: isBoard ? TranscriptBoardSample.root : nil)
        transcript.delegate = self
        self.transcript = transcript

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: 820),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = isBoard ? "Transcript · board" : "Transcript"
        window.delegate = self
        window.contentView = makeContent(transcript)
        window.center()
        window.makeKeyAndOrderFront(nil)
        self.window = window
        installKeys()

        if isWide {
            window.title = "Transcript · wide"
            transcript.setItems(TranscriptWideSample.items)
            if environment["DRAKKAR_TRANSCRIPT_UNFOLD"] == "1" {
                transcript.setAllExpanded(true)
            }
            if let prompt = environment["DRAKKAR_TRANSCRIPT_PROMPT"].flatMap({ Int($0) }) {
                transcript.scrollToPrompt(prompt)
            }
            if let x = environment["DRAKKAR_TRANSCRIPT_SCROLL_X"].flatMap({ Double($0) }) {
                transcript.scrollStripsSideways(to: x)
            }
            if let query = environment["DRAKKAR_TRANSCRIPT_FIND"] {
                searchField.stringValue = query
                showsFirstMatch = true
                transcript.search(query)
            }
        } else if isBoard {
            transcript.setItems(TranscriptBoardSample.items)
            if environment["DRAKKAR_TRANSCRIPT_UNFOLD"] == "1" {
                transcript.setAllExpanded(true)
            }
            transcript.scrollToPrompt(environment["DRAKKAR_TRANSCRIPT_PROMPT"].flatMap { Int($0) } ?? 1)
            if let query = environment["DRAKKAR_TRANSCRIPT_FIND"] {
                searchField.stringValue = query
                transcript.search(query)
            }
        } else {
            load(
                source.map { URL(fileURLWithPath: $0) },
                live: environment["DRAKKAR_TRANSCRIPT_LIVE"] == "1",
                repeats: environment["DRAKKAR_TRANSCRIPT_REPEAT"].flatMap { Int($0) } ?? 1
            )
        }
        refreshStatus()
    }

    private func makeContent(_ transcript: TranscriptView) -> NSView {
        searchField.placeholderString = "Find"
        searchField.delegate = self
        searchField.sendsSearchStringImmediately = true
        status.textColor = Theme.Color.textMuted.nsColor
        status.font = Theme.Text.monoSmall.nsFont
        // A narrow window cuts the status instead of growing to fit it.
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let bar = NSStackView(views: [searchField, status])
        bar.edgeInsets = NSEdgeInsets(
            top: Theme.Space.s6,
            left: Theme.Space.s16,
            bottom: Theme.Space.s6,
            right: Theme.Space.s16
        )
        let stack = NSStackView(views: [bar, transcript])
        stack.orientation = .vertical
        stack.spacing = 0
        stack.alignment = .leading
        bar.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        transcript.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        searchField.widthAnchor.constraint(equalToConstant: 300).isActive = true
        return stack
    }

    // MARK: - Loading

    private func load(_ path: URL?, live: Bool, repeats: Int) {
        feed = Task { [weak self] in
            guard let file = await Self.locate(path), let data = await Self.read(file) else {
                self?.log.error("No transcript to show")
                return
            }
            self?.window?.title = "Transcript · \(file.lastPathComponent)"
            self?.transcript?.projectRoot = await Self.projectRoot(of: file)
            guard live else {
                let started = ContinuousClock.now
                let items = await Self.parse(data, repeats: repeats)
                let parsed = ContinuousClock.now
                self?.transcript?.setItems(items)
                self?.applyNavigation()
                let shown = ContinuousClock.now
                self?.log.info(
                    "\(items.count, privacy: .public) items; parse \(parsed - started, privacy: .public), layout \(shown - parsed, privacy: .public)"
                )
                self?.refreshStatus()
                return
            }
            var parser = TranscriptParser()
            var offset = 0
            while offset < data.count, !Task.isCancelled {
                let end = min(data.count, offset + Self.liveChunk)
                parser.append(data.subdata(in: offset..<end))
                offset = end
                self?.transcript?.setItems(parser.items())
                self?.refreshStatus()
                try? await Task.sleep(for: .milliseconds(30))
            }
        }
    }

    /// Unfolds, opens at a prompt and finds, as the `DRAKKAR_TRANSCRIPT_*` variables ask.
    private func applyNavigation() {
        let environment = ProcessInfo.processInfo.environment
        guard let transcript else { return }
        if environment["DRAKKAR_TRANSCRIPT_UNFOLD"] == "1" {
            transcript.setAllExpanded(true)
        }
        if let prompt = environment["DRAKKAR_TRANSCRIPT_PROMPT"].flatMap({ Int($0) }) {
            transcript.scrollToPrompt(prompt)
        }
        if let x = environment["DRAKKAR_TRANSCRIPT_SCROLL_X"].flatMap({ Double($0) }) {
            transcript.scrollStripsSideways(to: x)
        }
        if let query = environment["DRAKKAR_TRANSCRIPT_FIND"] {
            searchField.stringValue = query
            showsFirstMatch = true
            transcript.search(query)
        }
    }

    @concurrent private static func read(_ file: URL) async -> Data? {
        try? Data(contentsOf: file)
    }

    /// The items, `repeats` times over: a stress run with thousands of items from one session.
    @concurrent private static func parse(_ data: Data, repeats: Int) async -> [TranscriptItem] {
        let items = TranscriptParser.parse(data)
        return (0..<max(1, repeats)).flatMap { _ in items }
    }

    @concurrent private static func locate(_ path: URL?) async -> URL? {
        path ?? pickTranscript()
    }

    /// The most recent session of a middling size, so the harness scrolls without being a stress test.
    nonisolated private static func pickTranscript() -> URL? {
        let projects = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard
            let enumerator = FileManager.default.enumerator(
                at: projects,
                includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles]
            )
        else { return nil }
        var best: (url: URL, date: Date)?
        for case let url as URL in enumerator where url.pathExtension == "jsonl" {
            // Subagent transcripts live in nested folders and read as fragments.
            guard url.deletingLastPathComponent().deletingLastPathComponent() == projects,
                let values = try? url.resourceValues(forKeys: Set(keys)),
                let size = values.fileSize, sizeRange.contains(size),
                let date = values.contentModificationDate
            else { continue }
            if best.map({ date > $0.date }) ?? true {
                best = (url, date)
            }
        }
        return best?.url
    }

    /// The working directory recorded in the transcript.
    @concurrent private static func projectRoot(of file: URL) async -> URL? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: SessionSummaryReader.headBytes)) ?? Data()
        return SessionSummaryReader.summary(
            head: head,
            tail: nil,
            messageCount: 0,
            transcript: file,
            modifiedAt: Date()
        )?.cwd
    }

    // MARK: - Keys

    private func installKeys() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.window else { return event }
            return self.handle(event) ? nil : event
        }
    }

    private func handle(_ event: NSEvent) -> Bool {
        guard let transcript else { return false }
        if event.charactersIgnoringModifiers == "\u{1B}", window?.firstResponder === searchField.currentEditor() {
            window?.makeFirstResponder(transcript)
            return true
        }
        if event.modifierFlags.contains(.control), event.charactersIgnoringModifiers == "o" {
            transcript.toggleAllExpanded()
            refreshStatus()
            return true
        }
        guard window?.firstResponder !== searchField.currentEditor(), navigate(event.characters, in: transcript)
        else { return false }
        refreshStatus()
        return true
    }

    /// The keys of the Session screen: `/` find, `n` `N`, `[` `]`, `g` `G`.
    private func navigate(_ key: String?, in transcript: TranscriptView) -> Bool {
        let prompt = transcript.currentPrompt ?? -1
        switch key {
        case "/":
            window?.makeFirstResponder(searchField)
        case "n":
            transcript.showNextMatch()
        case "N":
            transcript.showPreviousMatch()
        case "[":
            transcript.scrollToPrompt(max(0, prompt - 1))
        case "]":
            transcript.scrollToPrompt(min(transcript.promptCount - 1, prompt + 1))
        case "g":
            transcript.scrollToTop()
        case "G":
            transcript.scrollToEnd()
        default:
            return false
        }
        return true
    }

    func controlTextDidChange(_ notification: Notification) {
        transcript?.search(searchField.stringValue)
        refreshStatus()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
        transcript?.showNextMatch()
        refreshStatus()
        return true
    }

    // MARK: - Status

    private func refreshStatus() {
        guard let transcript else { return }
        var parts = ["prompt \((transcript.currentPrompt ?? -1) + 1) of \(transcript.promptCount)"]
        if !searchField.stringValue.isEmpty {
            let current = transcript.currentMatch.map { "\($0 + 1)" } ?? "0"
            parts.append("match \(current) of \(transcript.matchCount)")
        }
        parts.append(transcript.isAllExpanded ? "⌃O fold all" : "⌃O unfold all")
        status.stringValue = parts.joined(separator: "  ·  ")
    }

    func transcriptView(_ view: TranscriptView, didChangeCurrentPrompt index: Int?) {
        refreshStatus()
    }

    func transcriptViewDidChangeFolding(_ view: TranscriptView) {
        refreshStatus()
    }

    func transcriptViewDidUpdateMatches(_ view: TranscriptView) {
        if showsFirstMatch, view.matchCount > 0 {
            showsFirstMatch = false
            view.showMatch(0)
        }
        refreshStatus()
    }

    func windowWillClose(_ notification: Notification) {
        feed?.cancel()
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
        keyMonitor = nil
    }
}

/// A made-up conversation about a daemon that keeps the ptys, as transcript items.
enum TranscriptBoardSample {
    static let root = URL(fileURLWithPath: "/Users/dev/drakkar")

    static var items: [TranscriptItem] {
        [
            .prompt(
                text: "Tabs die when Drakkar quits. Let the daemon own one pty per session so tabs can reattach.",
                date: time(14, 2)
            ),
            .exploration(
                Exploration(calls: [
                    call("Grep", "openpty", output: "Found 2 files"),
                    call("Read", path("daemon/session.py"), summary: "Read 212 lines"),
                    call("Read", path("daemon/conn.py"), summary: "Read 140 lines"),
                    call("Grep", "spawn_shell", output: "Found 1 file"),
                    call("Read", path("Sources/Drakkar/PaneView.swift"), summary: "Read 96 lines"),
                ])
            ),
            .answer(
                markdown: """
                    Today every tab spawns its own shell in `PaneView`, so the shell dies with the window. Plan:
                    1. `Session` owns the pty and a ring buffer of its output
                    2. The app attaches over a unix socket and gets the buffer replayed
                    3. `drakkar-daemon` keeps running when the app quits

                    Protocol: `attach`, `input`, `resize`, `detach`. **Start?**
                    """
            ),
            .prompt(text: "Go. Keep the protocol tiny.", date: time(14, 10)),
            .edit(
                edit(
                    "daemon/session.py",
                    additions: 18,
                    deletions: 4,
                    lines: [
                        line(.context, 41, "class Session:"),
                        line(.removed, 42, "    def __init__(self, argv):"),
                        line(.added, 42, "    def __init__(self, argv, buffer_size=64_000):"),
                        line(.added, 43, "        self.pid, self.fd = pty.fork()"),
                        line(.added, 44, "        self.buffer = RingBuffer(buffer_size)"),
                        line(.context, 52, "    def attach(self, client):"),
                        line(.removed, 53, "        client.send(self.read_all())"),
                        line(.added, 53, "        self.clients.add(client)"),
                        line(.added, 54, "        client.send(self.buffer.snapshot())"),
                    ]
                )
            ),
            .toolCall(
                ToolCall(
                    id: "b1",
                    name: "Bash",
                    argument: "python -m pytest tests/test_session.py -q",
                    output: """
                        ....F
                        FAILED tests/test_session.py::test_reattach_replays
                            def test_reattach_replays(session, client):
                                session.write(b"echo hi\\n")
                                session.attach(client)
                        >       assert client.received == b"$ echo hi\\nhi\\n"
                        E       AssertionError: b'' != b'$ echo hi\\nhi\\n'
                        1 failed, 4 passed in 0.52s
                        """,
                    state: .failed
                )
            ),
            .answer(markdown: "The replay is empty: the buffer is read before the pty output is drained. Fixing."),
            .edit(
                edit(
                    "daemon/session.py",
                    additions: 2,
                    deletions: 1,
                    lines: [
                        line(.context, 52, "    def attach(self, client):"),
                        line(.added, 53, "        self.drain()"),
                        line(.context, 54, "        self.clients.add(client)"),
                        line(.removed, 55, "        client.send(self.buffer.snapshot())"),
                        line(.added, 55, "        client.send(self.buffer.snapshot(), replay=True)"),
                    ]
                )
            ),
            .toolCall(
                ToolCall(
                    id: "b2",
                    name: "Bash",
                    argument: "python -m pytest tests/test_session.py -q",
                    output: "5 passed in 0.41s",
                    state: .succeeded
                )
            ),
            .prompt(text: "What happens if two clients attach to the same session?", date: time(14, 31)),
            .answer(
                markdown: """
                    Both see the same screen. Input from either goes to the pty, like two `tmux` clients:

                    ```python
                    def attach(self, client):
                        self.clients.add(client)
                        client.send(self.buffer.snapshot())
                    ```

                    On `resize` the smaller window wins, so nobody sees cut lines.
                    """
            ),
            .prompt(text: "Add a test for that.", date: time(14, 40)),
            .toolCall(ToolCall(id: "w1", name: "Write", argument: path("tests/test_session.py"))),
            .interruption,
            .prompt(text: "Use the two_clients fixture from conftest instead.", date: time(14, 42)),
            .edit(
                edit(
                    "tests/test_session.py",
                    additions: 9,
                    deletions: 0,
                    lines: [
                        line(.added, 61, "def test_two_clients_share_screen(session, two_clients):"),
                        line(.added, 62, "    a, b = two_clients"),
                        line(.added, 63, "    session.attach(a)"),
                        line(.added, 64, "    session.attach(b)"),
                        line(.added, 65, "    session.write(b\"ls\\n\")"),
                        line(.added, 66, ""),
                        line(.added, 67, "    assert a.received == b.received"),
                        line(.added, 68, "    session.resize(80, 24)  # the smaller one"),
                        line(.added, 69, "    assert session.size == (80, 24)"),
                    ]
                )
            ),
            .toolCall(
                ToolCall(
                    id: "b3",
                    name: "Bash",
                    argument: "python -m pytest tests/test_session.py -q",
                    output: "6 passed in 0.44s",
                    state: .succeeded
                )
            ),
            .prompt(text: "Commit it.", date: time(15, 20)),
            .toolCall(
                ToolCall(
                    id: "b4",
                    name: "Bash",
                    argument: "git commit -am \"feat(daemon): one pty per session\"",
                    output: """
                        [main 5e2c1d0] feat(daemon): one pty per session
                         2 files changed, 29 insertions(+), 5 deletions(-)
                        """,
                    state: .succeeded
                )
            ),
            .answer(markdown: "Committed as `5e2c1d0`."),
        ]
    }

    /// A turn with a task list, one long output line, peer messages and a recap, after ``items``.
    static var notices: [TranscriptItem] {
        let task = { (id: String, subject: String, status: TaskListEntry.Status) in
            TaskListEntry(id: id, subject: subject, status: status)
        }
        let json =
            "{\"sessions\":["
            + (1...60).map { "{\"id\":\($0),\"pty\":\"/dev/ttys0\($0 % 10)\"}" }
            .joined(separator: ",") + "]}"
        return [
            .prompt(
                text: "Track the reattach work as tasks and ask the helper for the socket path.",
                date: time(14, 31)
            ),
            .tasks(
                TaskListChange(
                    tasks: [
                        task("1", "Ring buffer per session", .completed),
                        task("2", "Replay on attach", .inProgress),
                        task("3", "Reattach tabs on launch", .pending),
                    ],
                    done: 1,
                    inProgress: 1,
                    open: 1
                )
            ),
            .toolCall(
                ToolCall(
                    id: "mcp",
                    name: "mcp__daemon__list_sessions",
                    argument: "all",
                    output: json,
                    state: .succeeded
                )
            ),
            .peerMessage(sender: "general-purpose", text: "Socket lives at ~/Library/Caches/drakkar/daemon.sock"),
            .peerMessage(
                sender: "general-purpose",
                text: """
                    Found two places that open the socket:
                    - daemon/conn.py binds it at start
                    - Sources/Drakkar/PaneView.swift connects on attach
                    Both use the same path; no permission checks yet.
                    """
            ),
            .tasks(
                TaskListChange(tasks: [task("2", "Replay on attach", .completed)], done: 2, inProgress: 0, open: 1)
            ),
            .recap("Replay on attach is done; reattaching tabs on launch is next."),
        ]
    }

    private static func time(_ hour: Int, _ minute: Int) -> Date? {
        Calendar.current.date(from: DateComponents(year: 2026, month: 10, day: 12, hour: hour, minute: minute))
    }

    private static func path(_ relative: String) -> String {
        root.appendingPathComponent(relative).path
    }

    private static func call(_ name: String, _ argument: String, output: String = "", summary: String? = nil)
        -> ToolCall
    {
        ToolCall(id: argument, name: name, argument: argument, output: output, summary: summary, state: .succeeded)
    }

    private static func line(_ kind: DiffLine.Kind, _ number: Int, _ text: String) -> DiffLine {
        DiffLine(
            kind: kind,
            text: text,
            oldNumber: kind == .added ? nil : number,
            newNumber: kind == .removed ? nil : number
        )
    }

    private static func edit(
        _ file: String,
        additions: Int,
        deletions: Int,
        lines: [DiffLine]
    ) -> FileEdit {
        let hunk = Hunk(oldStart: 41, oldCount: 0, newStart: 41, newCount: 0, header: "", lines: lines)
        return FileEdit(id: file, path: path(file), hunks: [hunk], additions: additions, deletions: deletions)
    }
}
