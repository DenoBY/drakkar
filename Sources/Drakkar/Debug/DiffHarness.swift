#if DEBUG
import AppKit
import DrakkarHost
import DrakkarModel
import DrakkarServices
import DrakkarUI
import os

/// A window with ``DiffView`` on real `git diff` output, to check by eye.
///
/// Files: a sample `daemon/conn.py` (diffed by `git diff --no-index`),
/// every file of commit `DRAKKAR_DIFF_REV` (default `161643c`) in `DRAKKAR_DIFF_REPO` (default
/// this checkout), and a generated 12 000-line file to check scrolling speed. Clicking a line
/// number toggles a note below the line.
///
/// For screenshots without a keyboard: `DRAKKAR_DIFF_FILE` (index), `DRAKKAR_DIFF_MODE`
/// (`whole`, `changes`, `final`), `DRAKKAR_DIFF_EXPAND` (gap index), `DRAKKAR_DIFF_NOTE` (new
/// line), `DRAKKAR_DIFF_FIND` (query), `DRAKKAR_DIFF_LINE` (new line to scroll to),
/// `DRAKKAR_DIFF_SCROLL_X` (points to scroll sideways).
final class DiffHarness: NSObject, DiffViewDelegate {
    private let log = Logger(subsystem: "dev.drakkar", category: "git")
    private let git = CLIGitClient(runner: SystemProcessRunner())
    private var window: NSWindow?
    private let diffView = DiffView()
    private let filePopup = NSPopUpButton()
    private let modeControl = NSSegmentedControl(
        labels: ["Whole file", "Changes", "Final"],
        trackingMode: .selectOne,
        target: nil,
        action: nil
    )
    private let findField = NSSearchField()
    private var documents: [DiffDocument] = []
    private var notes: Set<DiffLineID> = []
    private var findIndex = 0

    /// Creates the harness and shows its window.
    static func open() -> DiffHarness {
        let harness = DiffHarness()
        harness.show()
        return harness
    }

    private func show() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 920, height: 760),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Diff harness"
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = makeContent()
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(diffView)
        self.window = window
        Task { [weak self] in await self?.load() }
    }

    private func makeContent() -> NSView {
        diffView.delegate = self
        filePopup.target = self
        filePopup.action = #selector(pickFile)
        modeControl.target = self
        modeControl.action = #selector(pickMode)
        modeControl.selectedSegment = 1
        findField.placeholderString = "Find"
        findField.target = self
        findField.action = #selector(find)
        let bar = NSStackView(views: [filePopup, NSView(), findField, modeControl])
        bar.edgeInsets = NSEdgeInsets(
            top: Theme.Space.s6,
            left: Theme.Space.s12,
            bottom: Theme.Space.s6,
            right: Theme.Space.s12
        )
        filePopup.setContentHuggingPriority(.defaultLow, for: .horizontal)
        findField.widthAnchor.constraint(equalToConstant: 160).isActive = true
        let stack = NSStackView(views: [bar, diffView])
        stack.orientation = .vertical
        stack.spacing = 0
        stack.alignment = .width
        return stack
    }

    private func load() async {
        var loaded: [DiffDocument] = []
        if let sample = await sampleDocument() {
            loaded.append(sample)
        }
        await loaded.append(contentsOf: commitDocuments())
        loaded.append(Self.largeDocument(lines: 12_000))
        documents = loaded
        filePopup.removeAllItems()
        filePopup.addItems(withTitles: loaded.map { "\($0.diff.change.path)  (\($0.diff.change.kind.rawValue))" })
        applyEnvironment()
    }

    private func applyEnvironment() {
        let environment = ProcessInfo.processInfo.environment
        let file = environment["DRAKKAR_DIFF_FILE"].flatMap(Int.init) ?? 0
        filePopup.selectItem(at: file)
        show(file)
        let modes: [String: DiffMode] = ["whole": .wholeFile, "changes": .changes, "final": .final]
        if let mode = environment["DRAKKAR_DIFF_MODE"].flatMap({ modes[$0] }) {
            diffView.mode = mode
            self.diffView(diffView, didChangeModeTo: mode)
        }
        if let gap = environment["DRAKKAR_DIFF_EXPAND"].flatMap(Int.init) {
            diffView.expandFold(gap: gap)
        }
        if let line = environment["DRAKKAR_DIFF_NOTE"].flatMap(Int.init),
            let row = diffView.rows.lazy.compactMap(\.line).first(where: { $0.newNumber == line })
        {
            self.diffView(diffView, didClickLineNumberOf: row)
        }
        if let query = environment["DRAKKAR_DIFF_FIND"] {
            findField.stringValue = query
            findIndex = -1
            find()
        }
        if let line = environment["DRAKKAR_DIFF_LINE"].flatMap(Int.init) {
            diffView.scroll(to: .new(line))
        }
        if let x = environment["DRAKKAR_DIFF_SCROLL_X"].flatMap(Double.init),
            let scroll = diffView.subviews.lazy.compactMap({ $0 as? NSScrollView }).first
        {
            scroll.contentView.scroll(to: NSPoint(x: x, y: scroll.contentView.bounds.minY))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }

    private func show(_ index: Int) {
        guard documents.indices.contains(index) else { return }
        notes = []
        diffView.noteLines = []
        diffView.document = documents[index]
        diffView.showFindMatches([], current: nil)
    }

    @objc private func pickFile() {
        show(filePopup.indexOfSelectedItem)
    }

    @objc private func pickMode() {
        diffView.mode = DiffMode.allCases[modeControl.selectedSegment]
    }

    @objc private func find() {
        let matches = diffView.matches(of: findField.stringValue)
        findIndex = matches.isEmpty ? 0 : (findIndex + 1) % matches.count
        diffView.showFindMatches(matches, current: matches.isEmpty ? nil : findIndex)
    }

    func diffView(_ diffView: DiffView, didChangeModeTo mode: DiffMode) {
        modeControl.selectedSegment = DiffMode.allCases.firstIndex(of: mode) ?? 1
    }

    func diffView(_ diffView: DiffView, didClickLineNumberOf line: DiffRowLine) {
        if notes.remove(line.id) != nil {
            diffView.setAccessory(nil, below: line.id)
        } else {
            notes.insert(line.id)
            let label = NSTextField(
                labelWithString: "Note on \(line.id): \(line.text.trimmingCharacters(in: .whitespaces))"
            )
            label.textColor = Theme.Color.textPrimary.nsColor
            label.drawsBackground = true
            label.backgroundColor = Theme.Color.surfaceSidebar.nsColor
            label.frame.size.height = 32
            diffView.setAccessory(label, below: line.id)
        }
        diffView.noteLines = notes
    }

    // MARK: - Sources

    private static var repository: URL {
        if let path = ProcessInfo.processInfo.environment["DRAKKAR_DIFF_REPO"] {
            return URL(filePath: path)
        }
        return URL(filePath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
    }

    private func commitDocuments() async -> [DiffDocument] {
        let revision = ProcessInfo.processInfo.environment["DRAKKAR_DIFF_REV"] ?? "161643c"
        let repository = Self.repository
        do {
            let diffs = try await git.diff(.commit(revision), paths: [], contextLines: 3, in: repository)
            var documents: [DiffDocument] = []
            for diff in diffs {
                let data =
                    diff.change.kind == .deleted
                    ? Data()
                    : try await git.fileContents(diff.change.path, at: .ref(revision), in: repository)
                let lines = data.map { DiffDocument.lines(of: String(bytes: $0, encoding: .utf8) ?? "") }
                documents.append(DiffDocument(diff: diff, newFileLines: lines))
            }
            return documents
        } catch {
            log.error("Diff of \(revision, privacy: .public) failed: \(String(describing: error))")
            return []
        }
    }

    /// Diffs the sample `daemon/conn.py` with `git diff --no-index` in a temporary folder.
    private func sampleDocument() async -> DiffDocument? {
        let folder = FileManager.default.temporaryDirectory.appending(path: "drakkar-diff-harness")
        let old = folder.appending(path: "a/daemon/conn.py")
        let new = folder.appending(path: "b/daemon/conn.py")
        let newText = Self.sampleHead + Self.sampleNewBody
        do {
            for (url, text) in [(old, Self.sampleHead + Self.sampleOldBody), (new, newText)] {
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try Data(text.utf8).write(to: url)
            }
            let result = try await SystemProcessRunner().run(
                ProcessRequest(
                    executable: "git",
                    arguments: [
                        "diff", "--no-index", "-U3", "--no-color", "--src-prefix=", "--dst-prefix=",
                        "a/daemon/conn.py", "b/daemon/conn.py",
                    ],
                    currentDirectory: folder
                )
            )
            guard var diff = GitParser.unifiedDiff(result.stdoutText).first else { return nil }
            diff.change.path = "daemon/conn.py"
            return DiffDocument(diff: diff, newFileLines: DiffDocument.lines(of: newText))
        } catch {
            log.error("Sample diff failed: \(String(describing: error))")
            return nil
        }
    }

    /// A long file with a change every 60 lines, built without git.
    private static func largeDocument(lines count: Int) -> DiffDocument {
        let newLines = (1...count).map { "    value_\($0) = compute(\($0), scale=\($0 % 7))  # line \($0)" }
        var hunks: [Hunk] = []
        var oldOffset = 0
        for start in stride(from: 30, to: count - 10, by: 60) {
            var lines: [DiffLine] = []
            for number in start..<(start + 3) {
                lines.append(
                    DiffLine(
                        kind: .context,
                        text: newLines[number - 1],
                        oldNumber: number + oldOffset,
                        newNumber: number
                    )
                )
            }
            let changed = start + 3
            lines.append(
                DiffLine(
                    kind: .removed,
                    text: "    value_\(changed) = compute(\(changed), scale=1)  # line \(changed)",
                    oldNumber: changed + oldOffset,
                    newNumber: nil
                )
            )
            lines.append(DiffLine(kind: .added, text: newLines[changed - 1], oldNumber: nil, newNumber: changed))
            lines.append(DiffLine(kind: .added, text: newLines[changed], oldNumber: nil, newNumber: changed + 1))
            for number in (changed + 2)..<(changed + 5) {
                lines.append(
                    DiffLine(
                        kind: .context,
                        text: newLines[number - 1],
                        oldNumber: number + oldOffset - 1,
                        newNumber: number
                    )
                )
            }
            var hunk = Hunk(
                oldStart: start + oldOffset,
                oldCount: 7,
                newStart: start,
                newCount: 8,
                header: "",
                lines: lines
            )
            WordDiff.apply(to: &hunk)
            hunks.append(hunk)
            oldOffset -= 1
        }
        let change = FileChange(
            path: "generated/large.py",
            kind: .modified,
            additions: hunks.count * 2,
            deletions: hunks.count
        )
        return DiffDocument(diff: FileDiff(change: change, hunks: hunks), newFileLines: newLines)
    }

    private static let sampleHead = #"""
        """Connections from the app to the Drakkar daemon on a host."""

        from __future__ import annotations

        import subprocess
        from subprocess import PIPE

        from .client import DaemonClient
        from .session import Session

        PROTOCOL_VERSION = 2
        CONNECT_TIMEOUT = 10.0


        def ssh_argv(host: str, *command: str) -> list[str]:
            """The ssh command line that runs `command` on `host`."""
            return ['ssh', '-o', 'BatchMode=yes', host, *command]


        def parse_hello(line: bytes) -> int:
            """Protocol version from the daemon's first line."""
            name, _, version = line.decode().partition(' ')
            if name != 'drakkar':
                raise ValueError(f'not a drakkar daemon: {name!r}')
            return int(version)


        def is_local(host: str) -> bool:
            return host in ('localhost', '127.0.0.1')


        class ConnectionError(Exception):
            """The host could not be reached or the daemon did not answer."""


        class Connection:
            """One ssh connection to a host, shared by its sessions."""

            PROTOCOL = 2


        """#

    private static let sampleOldBody = #"""
            def __init__(self, host: str) -> None:
                self.host = host
                self._proc = None

            def open(self) -> None:
                argv = ['ssh', self.host, 'python3', '-', '--helper']
                self._proc = subprocess.Popen(argv, stdin=PIPE, stdout=PIPE)

            def attach(self, session_id: str) -> Session:
                session = self._daemon.call('attach', id=session_id)
                self._attached[session_id] = session
                return session

            def close(self) -> None:
                # sessions keep running on the host
                if self._proc is not None:
                    self._proc.kill()
                if self._daemon is not None:
                    self._daemon.close()
                    self._daemon = None
                self._attached.clear()

            def sessions(self) -> list[Session]:
                """Sessions attached through this connection."""
                return list(self._attached.values())

            def __repr__(self) -> str:
                return f'Connection({self.host!r})'

        """#

    private static let sampleNewBody = #"""
            def __init__(self, host: str) -> None:
                self.host = host
                self._daemon: DaemonClient | None = None
                self._attached: dict[str, Session] = {}

            def open(self) -> None:
                argv = ['ssh', self.host, 'drakkar-daemon', '--stdio']
                self._daemon = DaemonClient.spawn(argv)
                self._daemon.hello(version=PROTOCOL_VERSION)

            def attach(self, session_id: str) -> Session:
                if session_id in self._attached:
                    return self._attached[session_id]
                session = self._daemon.call('attach', id=session_id)
                self._attached[session_id] = session
                return session

            def close(self) -> None:
                # sessions keep running on the host
                if self._daemon is not None:
                    self._daemon.close()
                    self._daemon = None
                self._attached.clear()

            def sessions(self) -> list[Session]:
                """Sessions attached through this connection."""
                return list(self._attached.values())

            def __repr__(self) -> str:
                return f'Connection({self.host!r})'

        """#
}
#endif
