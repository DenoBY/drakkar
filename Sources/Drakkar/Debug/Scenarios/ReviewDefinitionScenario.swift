#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// Go to definition in Review's diff, as in Files.
///
/// A workspace changed two Python files. Review of it asks over the diff whether the project's language servers
/// may start, in each tab of a diff and again when a tab comes back in front; Start runs the server. While it indexes,
/// the corner of the status bar shows it with its share, ⌘ over a name says so in the tooltip and ⌘-click in a notice;
/// the corner empties once it is done. ⌘ over a name of an added line underlines it, the server knowing its
/// definition; over the same name on a removed line it does not, that line is not in the file. ⌘-click on a name
/// defined in the other changed file shows its diff in the same tab, the cursor on the definition's line; on a name
/// defined in a file the workspace did not change, that file opens in a tab beside it on the definition's line. The
/// Changes panel stays open all the while.
///
/// A ⌘-click that cannot go says why in a notice: no server for the language installed (a Ruby file), the server
/// stopped after its crashes, which Go to definition of the menu starts again, and edits not saved in the file's
/// editor. A plain click and a ⌘-click on a word without a definition say nothing.
///
/// The server is a stand-in named `pyright-langserver`
/// (``LanguageServerScenario/installServer(root:servers:script:)``), which answers a definition with the `def` or
/// `class` of the name under the position in the files it was told of or the `.py` files beside the asked one. It
/// indexes at 42% until `pyright-langserver.indexed` lies beside it and exits while `pyright-langserver.crash` does.
/// The Ruby server `lsp.json` names is not there.
enum ReviewDefinitionScenario {
    static let app = "app.py"
    static let models = "models.py"
    static let util = "util.py"
    static let ruby = "rakefile.rb"
    static let rubyLine = "puts greeting"
    static let committed = [
        app: "from models import make_shop\nfrom util import helper\n\nhelper()\n",
        models: "class Shop:\n    pass\n",
        util: "import os\n\n\ndef helper():\n    return os.sep\n",
        ruby: "puts 1\n",
    ]
    static let shopLine = "shop = make_shop()"
    static let helperLine = "print(helper())"
    static let removedLine = "helper()"
    static let changed = [
        app: "from models import make_shop\nfrom util import helper\n\n\(shopLine)\n\(helperLine)\n",
        models: "class Shop:\n    pass\n\n\ndef make_shop():\n    return Shop()\n",
        ruby: "\(rubyLine)\n",
    ]
    /// `greeting` on the one line of the Ruby file.
    static let greeting = DiffTextMatch(line: .new(1), range: 5..<13)
    /// `print` on the fifth line of `app.py`: no file defines it.
    static let printWord = DiffTextMatch(line: .new(5), range: 0..<5)
    /// `make_shop` on the line Review shows it in `app.py`: the fourth line of the new file.
    static let makeShop = DiffTextMatch(line: .new(4), range: 7..<16)
    /// `helper` on the removed line, the fourth of the old file.
    static let removedHelper = DiffTextMatch(line: .old(4), range: 0..<6)
    /// `helper` on the fifth line of the new file.
    static let helper = DiffTextMatch(line: .new(5), range: 6..<12)
    /// `def make_shop` in the changed `models.py`, one-based.
    static let makeShopDefinition = 5
    /// `def helper` in `util.py`, which the workspace did not change: the name's start, zero-based.
    static let helperDefinition = BufferPosition(line: 3, column: 4)

    static let scenario = Scenario(
        block: .review,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Diff/DiffView+Definition.swift",
            "Sources/DrakkarUI/Diff/DiffContentView.swift",
            "Sources/DrakkarUI/Diff/DiffView+Lines.swift",
            "Sources/DrakkarUI/Review/ReviewDiffTabView.swift",
            "Sources/DrakkarUI/Review/ReviewDiffTabView+Definitions.swift",
            "Sources/DrakkarUI/Review/ReviewCoordinator.swift",
            "Sources/DrakkarUI/Files/FilesWorkAreaProvider.swift",
            "Sources/DrakkarUI/Files/FilesBars.swift",
            "Sources/DrakkarState/Files/FileLanguageServers+Review.swift",
            "Sources/DrakkarState/Files/FileLanguageServers.swift",
            "Sources/DrakkarState/Files/FileLanguageServers+Features.swift",
            "Sources/DrakkarState/Files/FileLanguageServers+Starts.swift",
            "Sources/DrakkarServices/LSP/LanguageServer.swift",
            "Sources/DrakkarState/Files/DefinitionLink.swift",
            "Sources/DrakkarState/Project/ProjectStore+LanguageServers.swift",
        ),
        summary:
            "Review asks Start / Not now; indexing shows in the corner and at ⌘; ⌘ underlines a defined name, ⌘-click shows "
            + "its changed file's diff or opens the file beside it, Changes staying; without a server, after its crashes "
            + "and over unsaved edits a ⌘-click says why, a word without a definition says nothing"
    ) { s in
        let indexed = s.root.url.appending(path: "bin/pyright-langserver.indexed")
        let repo = try await s.prepare(
            "Make shop with three Python files, a Ruby one and a stand-in pyright in the scenario's lsp.json"
        ) {
            try LanguageServerScenario.installServer(
                root: s.root.url,
                servers: ["python": "pyright-langserver"],
                missing: ["ruby": "ruby-lsp"],
                script: script
            )
            let repo = try await s.disk.makeGitRepository("shop")
            try await s.disk.commit("Add the shop", writing: committed, in: repo)
            return repo
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        let (workspace, _) = try await MergeToolScenario.claudeInNewWorkspace(window: window, project: project, s: s)

        try await s.prepare("The workspace's claude changes \(app) and adds make_shop to \(models)") {
            for (file, text) in changed { try s.disk.write(text, to: file, in: workspace.path) }
        }

        try await s.step("Choose View › Review", within: .seconds(30)) {
            try s.user.choose("View", "Review", in: window)
        } expect: {
            _ = try s.ui.changedFileRow(app, in: window)
            _ = try s.ui.changedFileRow(models, in: window)
        }

        let files = try s.ui.files(of: project)
        try await s.step("Click \(app) in CHANGED FILES") {
            try s.user.press(try s.ui.changedFileRow(app, in: window))
        } expect: {
            try requireShown(app, in: window, s: s)
            try ScenarioCheckFailure.requireEqual(
                files.languages.reviewServerStatus,
                .off("pyright"),
                "the server's state"
            )
            _ = try s.ui.serverQuestion(in: window)
        }
        await s.shot("asks", of: window)
        try await asksInEachTab(window: window, s: s)

        let claude = try s.found(project.openTabs.first { $0.content == .panes }, "claude's tab")
        try await s.step("Click claude's tab") {
            try s.user.press(try s.ui.tab(project.tabState.title(of: claude), in: window))
        } expect: {
            try s.check(project.activeTab === claude, "claude's tab in front", got: "another tab")
            // The diff hidden, not only its tab left: it lets go of its file then.
            try s.check((try? s.ui.diffView(in: window)) == nil, "the diff hidden", got: "on screen")
            _ = try s.ui.changedFileRow(app, in: window)
            try ScenarioCheckFailure.requireEqual(
                files.languages.reviewServerStatus,
                LanguageStatus.none,
                "the server's state"
            )
        }

        // The diff comes back: the question with it, though nothing is picked again.
        try await s.step("Click \(app)'s tab") {
            try s.user.press(try s.ui.tab(app, in: window))
        } expect: {
            try requireShown(app, in: window, s: s)
            try ScenarioCheckFailure.requireEqual(
                files.languages.reviewServerStatus,
                .off("pyright"),
                "the server's state"
            )
            _ = try s.ui.serverQuestion(in: window)
        }

        try await s.step("Click Start") {
            try s.user.press(try s.ui.button("Start", in: window, inside: try s.ui.serverQuestion(in: window)))
        } expect: {
            try s.check((try? s.ui.serverQuestion(in: window)) == nil, "the question gone", got: "still asked")
            try ScenarioCheckFailure.requireEqual(
                files.languages.reviewServerStatus,
                .indexing("pyright"),
                "the server's state"
            )
        }

        try await s.step("Wait for the indexing in the corner of the status bar") {
        } expect: {
            let told = try s.ui.activityCorner(in: window).accessibilityValue() as? String ?? ""
            try s.check(told.hasPrefix("pyright · Indexing · 42%"), "the indexing with its share", got: told)
        }
        await s.shot("indexing", of: window)

        let stillIndexing = "pyright is still indexing"
        try await s.step("Hold ⌘ over make_shop in “\(shopLine)” while the server indexes") {
            try s.user.hover(at: try middle(of: makeShop, in: window, s: s), modifiers: .command, in: window)
        } expect: {
            let tip = try s.user.viewAt(try middle(of: makeShop, in: window, s: s), in: window).toolTip
            try ScenarioCheckFailure.requireEqual(tip, stillIndexing, "the tooltip")
            try ScenarioCheckFailure.requireEqual(try s.ui.diffView(in: window).shownDefinitionLink, nil, "the link")
        }

        try await s.step("⌘-click make_shop while the server indexes") {
            try s.user.click(at: try middle(of: makeShop, in: window, s: s), modifiers: .command, in: window)
        } expect: {
            let told = s.app.store.noticeCenter.stacks.values.joined().contains { notice in
                if case .message(let message) = notice.content { message.title == stillIndexing } else { false }
            }
            try s.check(told, "a notice that \(stillIndexing)", got: "none")
            try requireShown(app, in: window, s: s)
        }
        await s.shot("still-indexing", of: window)

        try await s.prepare("The server finishes indexing") {
            try s.disk.write("", to: indexed.lastPathComponent, in: indexed.deletingLastPathComponent())
        }

        try await s.step("Wait for the server to be ready") {
        } expect: {
            try ScenarioCheckFailure.requireEqual(
                files.languages.reviewServerStatus,
                .ready("pyright"),
                "the server's state"
            )
            try s.check(s.ui.hasNoActivityCorner(in: window), "the corner empty", got: "the corner")
        }

        try await s.step("Hold ⌘ over make_shop in “\(shopLine)”") {
            try s.user.hover(at: try middle(of: makeShop, in: window, s: s), modifiers: .command, in: window)
        } expect: {
            let diff = try s.ui.diffView(in: window)
            try ScenarioCheckFailure.requireEqual(diff.shownDefinitionLink, makeShop, "the link")
            try requireUnderline(under: makeShop, in: window, s: s)
        }
        await s.shot("link", of: window)

        var movedAt = ContinuousClock.now
        try await s.step("Hold ⌘ over helper in the removed line “\(removedLine)”") {
            movedAt = .now
            try s.user.hover(at: try middle(of: removedHelper, in: window, s: s), modifiers: .command, in: window)
        } expect: {
            // The link would come after the hover's delay and the server's answer: no link a second on is none.
            let waited = ContinuousClock.now - movedAt
            try s.check(waited > .seconds(1), "a second since the mouse moved", got: "\(waited)")
            let diff = try s.ui.diffView(in: window)
            try ScenarioCheckFailure.requireEqual(diff.shownDefinitionLink, nil, "the link")
        }

        try await s.step("⌘-click make_shop in “\(shopLine)”") {
            try s.user.click(at: try middle(of: makeShop, in: window, s: s), modifiers: .command, in: window)
        } expect: {
            try requireShown(models, in: window, s: s)
            let diff = try s.ui.diffView(in: window)
            let picked = diff.pick?.rows.map(\.newNumber)
            try ScenarioCheckFailure.requireEqual(picked, [makeShopDefinition], "the line of the cursor")
            try s.check(diff.hasKeyboard, "the diff with the keyboard", got: "\(s.ui.focus(in: window)) focused")
            try s.check(project.viewState.isChangesPanelShown, "the Changes panel", got: "hidden")
        }
        await s.shot("changed-file", of: window)

        try await s.step("Click \(app) in CHANGED FILES") {
            try s.user.press(try s.ui.changedFileRow(app, in: window))
        } expect: {
            try requireShown(app, in: window, s: s)
            try ScenarioCheckFailure.requireEqual(
                files.languages.reviewServerStatus,
                .ready("pyright"),
                "the server's state"
            )
            _ = try middle(of: helper, in: window, s: s)
        }

        try await s.step("⌘-click helper in “\(helperLine)”") {
            try s.user.click(at: try middle(of: helper, in: window, s: s), modifiers: .command, in: window)
        } expect: {
            try s.check(project.viewState.isChangesPanelShown, "the Changes panel", got: "hidden")
            _ = try s.ui.changedFileRow(app, in: window)
            _ = try s.ui.tab(app, in: window)
            let active = try s.found(files.active, "a file open")
            try ScenarioCheckFailure.requireEqual(active.path, util, "the open file")
            try ScenarioCheckFailure.requireEqual(
                PathKey.normalized(active.copy),
                PathKey.normalized(workspace.path),
                "the copy of the open file"
            )
            try ScenarioCheckFailure.requireEqual(active.caret, helperDefinition, "the caret")
        }
        await s.shot("unchanged-file", of: window)

        try await noServer(window: window, s: s)
        try await quietClicks(window: window, project: project, s: s)
        try await crashedServer(files: files, window: window, s: s)
        try await unsavedEdits(workspace: workspace, project: project, window: window, s: s)
    }

    /// The question is over the diff of each tab, a new one opened while another asked too.
    private static func asksInEachTab(window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Double-click \(app): its tab stays") {
            let row = try s.ui.changedFileRow(app, in: window)
            try s.user.doubleClick(at: try UIProbe.spot(of: row), in: window)
        } expect: {
            try requireShown(app, in: window, s: s)
            try s.check(!s.ui.isPreview(try s.ui.tab(app, in: window)), "\(app) kept", got: "a preview")
        }
        for file in [models, app] {
            try await s.step("Click \(file) in CHANGED FILES") {
                try s.user.press(try s.ui.changedFileRow(file, in: window))
            } expect: {
                try requireShown(file, in: window, s: s)
                _ = try s.ui.serverQuestion(in: window)
            }
        }
    }

    // MARK: - Why a ⌘-click cannot go

    /// `lsp.json` names a Ruby server that is not on the disk.
    private static func noServer(window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Click \(ruby) in CHANGED FILES") {
            try s.user.press(try s.ui.changedFileRow(ruby, in: window))
        } expect: {
            try requireShown(ruby, in: window, s: s)
            _ = try middle(of: greeting, in: window, s: s)
        }
        try await s.step("⌘-click greeting in “\(rubyLine)”") {
            try s.user.click(at: try middle(of: greeting, in: window, s: s), modifiers: .command, in: window)
        } expect: {
            try requireNotice("No language server for Ruby", "Install ruby-lsp: Settings › Languages", in: window, s: s)
            try requireShown(ruby, in: window, s: s)
        }
        await s.shot("refused-no-server", of: window)
    }

    /// A plain click on a name and a ⌘-click on a word no file defines: no notice, the same file shown.
    private static func quietClicks(window: NSWindow, project: ProjectStore, s: ScenarioContext) async throws {
        try await s.step("Click \(app) in CHANGED FILES") {
            try s.user.press(try s.ui.changedFileRow(app, in: window))
        } expect: {
            try requireShown(app, in: window, s: s)
            _ = try middle(of: printWord, in: window, s: s)
            let left = s.ui.views(in: window).contains { $0 is NoticeView }
            try s.check(!left, "the notices before gone", got: "still shown")
        }
        for (name, word, modifiers) in [
            ("Click make_shop", makeShop, NSEvent.ModifierFlags()), ("⌘-click print", printWord, .command),
        ] {
            let before = s.app.store.noticeCenter.history.count
            var clicked = ContinuousClock.now
            try await s.step(name) {
                clicked = .now
                try s.user.click(at: try middle(of: word, in: window, s: s), modifiers: modifiers, in: window)
            } expect: {
                // The server's answer would come within a second: nothing told by then is nothing.
                let waited = ContinuousClock.now - clicked
                try s.check(waited > .seconds(1), "a second since the click", got: "\(waited)")
                let told = s.ui.views(in: window).contains { $0 is NoticeView }
                try s.check(!told, "no notice", got: s.ui.summary(of: window))
                try ScenarioCheckFailure.requireEqual(s.app.store.noticeCenter.history.count, before, "the notices")
                try requireShown(app, in: window, s: s)
            }
        }
    }

    /// The server crashes at each start: past its restarts a ⌘-click says it stopped, and Go to definition of the
    /// line's menu starts it again.
    private static func crashedServer(files: FilesStore, window: NSWindow, s: ScenarioContext) async throws {
        let crash = s.root.url.appending(path: "bin/pyright-langserver.crash")
        try await s.prepare("The server crashes, and again at every start") {
            try Data().write(to: crash)
        }
        try await s.step("Wait for Drakkar to give up starting it", within: .seconds(90)) {
        } expect: {
            let status = files.languages.reviewServerStatus
            // The crash it ran into, or the start that failed after it: only the user starts it again.
            switch status {
            case .crashedRepeatedly, .failed: break
            default: throw ScenarioCheckFailure(expected: "the server given up", actual: "\(status)")
            }
        }
        try await s.step("⌘-click make_shop with the server stopped") {
            try s.user.click(at: try middle(of: makeShop, in: window, s: s), modifiers: .command, in: window)
        } expect: {
            let detail = "Go to definition in the line menu starts it again"
            try requireNotice("pyright stopped", detail, in: window, s: s)
            try requireShown(app, in: window, s: s)
        }
        await s.shot("refused-server-stopped", of: window)

        try await s.prepare("The server works again") {
            try FileManager.default.removeItem(at: crash)
        }
        try await s.step("Right-click make_shop") {
            try s.user.rightClick(at: try middle(of: makeShop, in: window, s: s), in: window)
        } expect: {
            _ = try s.ui.menuItem("Go to definition", in: window)
        }
        try await s.step("Click Go to definition", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("Go to definition", in: window))
        } expect: {
            try requireShown(models, in: window, s: s)
            let picked = try s.ui.diffView(in: window).pick?.rows.map(\.newNumber)
            try ScenarioCheckFailure.requireEqual(picked, [makeShopDefinition], "the line of the cursor")
        }
    }

    /// The file open in an editor with edits not saved: the server has those, not the lines of the diff.
    private static func unsavedEdits(
        workspace: WorkspaceModel,
        project: ProjectStore,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        try await s.prepare("Autosave is off") {
            var settings = s.app.store.settings
            settings.autosave = false
            await s.app.store.appSettings.save(settings)
        }
        try await s.step("Click \(app) in CHANGED FILES") {
            try s.user.press(try s.ui.changedFileRow(app, in: window))
        } expect: {
            try requireShown(app, in: window, s: s)
        }
        try await s.step("Press Return, then i (Open in editor)") {
            s.user.type("\ni", in: window)
        } expect: {
            let active = try s.found(try s.ui.files(of: project).active, "a file open")
            try ScenarioCheckFailure.requireEqual(active.path, app, "the open file")
            let editor = try s.ui.editorText(in: window)
            try s.check(window.firstResponder === editor, "the editor focused", got: s.ui.focus(in: window))
        }
        try await s.step("Type “#” in it") {
            s.user.type("#", in: window)
        } expect: {
            let active = try s.found(try s.ui.files(of: project).active, "the open file")
            try s.check(active.isDirty, "edits not saved", got: "\(active.saveState)")
        }
        let diff = try s.found(project.openTabs.first { $0.isDiff }, "the diff's tab")
        try await s.step("Click \(app) in CHANGED FILES: its diff back in front of the editor") {
            try s.user.press(try s.ui.changedFileRow(app, in: window))
        } expect: {
            try s.check(project.activeTab === diff, "the diff in front", got: "another tab")
            try requireShown(app, in: window, s: s)
        }
        try await s.step("⌘-click make_shop with the edits not saved") {
            try s.user.click(at: try middle(of: makeShop, in: window, s: s), modifiers: .command, in: window)
        } expect: {
            try requireNotice("Save \(app) first", "It has edits not saved yet", in: window, s: s)
            try requireShown(app, in: window, s: s)
        }
        await s.shot("refused-unsaved", of: window)
    }

    /// Fails unless a notice on screen is titled `title` and says `detail` under it.
    private static func requireNotice(
        _ title: String,
        _ detail: String,
        in window: NSWindow,
        s: ScenarioContext
    ) throws {
        let notice = try s.notice(title, in: window)
        let texts = UIProbe.subtree(notice).compactMap { ($0 as? NSTextField)?.stringValue }
        try s.check(
            texts.contains { $0 == detail || $0.hasSuffix(" · " + detail) },
            "“\(detail)” under it",
            got: texts.joined(separator: " | ")
        )
    }

    /// Requires `path` shown in Review's diff.
    static func requireShown(_ path: String, in window: NSWindow, s: ScenarioContext) throws {
        let diff = try s.ui.diffView(in: window)
        let shown = try s.found(diff.document, "a file in the diff")
        try ScenarioCheckFailure.requireEqual(shown.diff.change.path, path, "the file in the diff")
    }

    /// The middle of a piece of the diff's code in the window.
    static func middle(of piece: DiffTextMatch, in window: NSWindow, s: ScenarioContext) throws -> NSPoint {
        let rect = try s.found(try s.ui.diffView(in: window).windowRect(of: piece), "a row of \(piece.line)")
        return NSPoint(x: rect.midX, y: rect.midY)
    }

    /// Requires the link's underline drawn under the middle of `piece`, in the link colour.
    private static func requireUnderline(under piece: DiffTextMatch, in window: NSWindow, s: ScenarioContext) throws {
        let diff = try s.ui.diffView(in: window)
        let rows = try s.found(ReviewWideLineScenario.scrollView(of: diff).documentView, "the diff's rows")
        let rect = rows.convert(try s.found(diff.windowRect(of: piece), "a row of \(piece.line)"), from: nil)
        let line = NSPoint(x: rect.midX, y: rect.minY + DiffMetrics().baseline + 1.5)
        try s.check(
            try s.ui.draws(Theme.Color.codeLink.nsColor, near: line, in: rows),
            "the underline in the link colour at \(line)",
            got: "none"
        )
    }

    /// A language server that knows where Python names are defined.
    static let script = #"""
        #!/usr/bin/python3
        import json
        import os
        import re
        import sys
        import threading
        import time
        from urllib.parse import quote, unquote, urlparse

        docs = {}


        \#(LanguageServerScenario.pythonRPC)


        written = threading.Lock()
        send_unlocked = send


        def send(message):
            with written:
                send_unlocked(message)


        def index():
            progress = {'token': 'index', 'value': {'kind': 'begin', 'title': 'Indexing', 'percentage': 0}}
            send({'method': '$/progress', 'params': progress})
            progress['value'] = {'kind': 'report', 'message': '3/7 files', 'percentage': 42}
            send({'method': '$/progress', 'params': progress})
            while not os.path.exists(sys.argv[0] + '.indexed'):
                time.sleep(0.1)
            progress['value'] = {'kind': 'end'}
            send({'method': '$/progress', 'params': progress})


        def crash():
            while not os.path.exists(sys.argv[0] + '.crash'):
                time.sleep(0.1)
            os._exit(1)


        threading.Thread(target=crash, daemon=True).start()


        def path_of(uri):
            return unquote(urlparse(uri).path)


        def texts(uri):
            yield uri, docs.get(uri, '')
            for other, text in docs.items():
                if other != uri:
                    yield other, text
            folder = os.path.dirname(path_of(uri))
            for name in sorted(os.listdir(folder)):
                other = 'file://' + quote(os.path.join(folder, name))
                if name.endswith('.py') and other not in docs:
                    with open(os.path.join(folder, name), encoding='utf-8') as source:
                        yield other, source.read()


        def definition(uri, position):
            rows = docs.get(uri, '').split('\n')
            if position['line'] >= len(rows):
                return []
            line = rows[position['line']]
            at = position['character']
            start = at
            while start > 0 and (line[start - 1].isalnum() or line[start - 1] == '_'):
                start -= 1
            word = re.match(r'\w+', line[start:])
            if not word:
                return []
            pattern = re.compile(r'^\s*(?:def|class)\s+(' + re.escape(word.group()) + r')\b')
            for other, text in texts(uri):
                for row, code in enumerate(text.split('\n')):
                    found = pattern.match(code)
                    if found:
                        place = {'start': {'line': row, 'character': found.start(1)},
                                 'end': {'line': row, 'character': found.end(1)}}
                        return [{'uri': other, 'range': place}]
            return []


        \#(LanguageServerScenario.pythonLoopHead)
            if method == 'initialize':
                capabilities = {'textDocumentSync': {'openClose': True, 'change': 1}, 'definitionProvider': True}
                send({'id': ident, 'result': {'capabilities': capabilities}})
            elif method == 'initialized':
                threading.Thread(target=index, daemon=True).start()
            elif method == 'textDocument/didOpen':
                docs[params['textDocument']['uri']] = params['textDocument']['text']
            elif method == 'textDocument/didChange':
                docs[params['textDocument']['uri']] = params['contentChanges'][-1]['text']
            elif method == 'textDocument/didClose':
                docs.pop(params['textDocument']['uri'], None)
            elif method == 'textDocument/definition':
                send({'id': ident, 'result': definition(params['textDocument']['uri'], params['position'])})
        \#(LanguageServerScenario.pythonLoopTail)
        """#
}
#endif
