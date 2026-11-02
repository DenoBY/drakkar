import AppKit
import DrakkarCore
import DrakkarState
import Foundation

/// The completion list fills a row's detail once the row is selected.
///
/// The list opens with its first row's detail, which the server sends only through
/// `completionItem/resolve`; arrows fill the row they land on, on one line and with the popup's width
/// unchanged. The answer for a row the selection already left is dropped, and that row is asked about again
/// when selected again. A row already answered asks nothing, and inserting it takes the auto-import from
/// that answer without another request.
///
/// The server is a stand-in that writes every question and answer to `<root>/bin/resolve.log`, and answers
/// about `alpha_lag` the first time only after a second and a half.
enum FilesCompletionScenario {
    private static let file = "app.py"
    private static let source = "value = 1\n"
    private static let oneDetail = "def alpha_one() -> int"
    private static let twoDetail = "def alpha_two(\n    name: str,\n) -> str"
    private static let twoRow = "def alpha_two( name: str, ) -> str"
    private static let lagDetail = "def alpha_lag() -> None"

    static let scenario = Scenario(
        block: .files,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Files/EditorLanguageController.swift",
            "Sources/DrakkarUI/Files/CompletionListLayout.swift",
            "Sources/DrakkarState/Files/CompletionRowResolver.swift",
            "Sources/DrakkarState/Files/FilesStore+Language.swift",
            "Sources/DrakkarCore/LSP/LSPFeatureTypes.swift",
            "Sources/DrakkarCore/LSP/CompletionRanking.swift",
            "Sources/DrakkarServices/LSP/LanguageServer.swift",
        ),
        summary:
            "Completion: selecting a row fills its detail from completionItem/resolve; a row left drops its answer, "
            + "a row answered asks nothing more, and inserting it brings the auto-import without another request"
    ) { s in
        let repo = try await s.prepare("Make shop with \(file) and a server that sends details only through resolve") {
            try LanguageServerScenario.installServer(
                root: s.root.url,
                servers: ["python": "pyright-langserver"],
                script: script
            )
            let repo = try await s.disk.makeGitRepository("shop")
            try await s.disk.commit("Add the app", writing: [file: source], in: repo)
            return repo
        }
        let window = try await s.openProject(repo)
        let log = s.root.url.appending(path: "bin/resolve.log")
        let project = try s.ui.project(at: repo)
        let mode = try s.ui.files(of: project)

        try await s.step("Press ⌘5 (Files)") {
            try s.user.press("5", .command, in: window)
        } expect: {
            _ = try s.ui.treeRow(file, in: window)
        }

        try await s.step("Click \(file) in the tree") {
            try s.user.press(try s.ui.treeRow(file, in: window))
        } expect: {
            try ScenarioCheckFailure.requireEqual(mode.active?.path, file, "the open file")
            _ = try s.ui.serverQuestion(in: window)
        }

        try await s.step("Click Start") {
            try s.user.press(try s.ui.button("Start", in: window, inside: try s.ui.serverQuestion(in: window)))
        } expect: {
            let active = try s.found(mode.active, "the open file")
            guard case .ready = active.languageStatus else {
                throw ScenarioCheckFailure(expected: "the server ready", actual: "\(active.languageStatus)")
            }
        }

        try await s.step("Put the keyboard in the editor") {
            try s.user.focus(try s.ui.editorText(in: window))
        } expect: {
            let editor = try s.ui.editorText(in: window)
            try s.check(window.firstResponder === editor, "the editor focused", got: s.ui.focus(in: window))
        }

        var width: CGFloat = 0
        try await s.step("Go to the end of the file and type “al”") {
            s.user.pressInFocus(String(Arrow.down), .command, in: window)
            s.user.type("al", in: window)
        } expect: {
            try requireSelected("alpha_one", in: window, s: s)
            try requireDetail("alpha_one", in: window, s: s, oneDetail)
            try requireDetail("alpha_two", in: window, s: s, "")
            try requireLogged(in: log, ["asked alpha_one", "answered alpha_one"])
            width = try listWidth(in: window, s: s)
        }
        await s.shot("first-row", of: window)

        try await s.step("Press ↓ to the second row, whose detail runs over three lines") {
            s.user.pressInFocus(String(Arrow.down), [], in: window)
        } expect: {
            try requireSelected("alpha_two", in: window, s: s)
            try requireDetail("alpha_two", in: window, s: s, twoRow)
            try requireDetail("alpha_one", in: window, s: s, oneDetail)
            try ScenarioCheckFailure.requireEqual(try listWidth(in: window, s: s), width, "the list's width")
        }
        await s.shot("second-row", of: window)

        try await s.step("Press ↓ to the row the server takes long to answer") {
            s.user.pressInFocus(String(Arrow.down), [], in: window)
        } expect: {
            try requireSelected("alpha_lag", in: window, s: s)
            try s.check(
                logged(log).contains("asked alpha_lag"),
                "the server asked",
                got: logged(log).joined(separator: ", ")
            )
        }

        var answeredAt: Date?
        try await s.step("Press ↑ before it answers, and wait for its answer") {
            s.user.pressInFocus(String(Arrow.up), [], in: window)
        } expect: {
            try requireSelected("alpha_two", in: window, s: s)
            try s.check(
                logged(log).contains("answered alpha_lag"),
                "the server's late answer",
                got: logged(log).joined(separator: ", ")
            )
            let seen = answeredAt ?? .now
            answeredAt = seen
            try s.check(Date.now.timeIntervalSince(seen) > 0.5, "half a second since the answer", got: "less")
            try requireDetail("alpha_lag", in: window, s: s, "")
        }

        try await s.step("Press ↓ to that row again: its answer was dropped, so the server is asked again") {
            s.user.pressInFocus(String(Arrow.down), [], in: window)
        } expect: {
            try requireSelected("alpha_lag", in: window, s: s)
            try requireDetail("alpha_lag", in: window, s: s, lagDetail)
            try ScenarioCheckFailure.requireEqual(
                logged(log).filter { $0 == "asked alpha_lag" }.count,
                2,
                "the times the server was asked about alpha_lag"
            )
        }

        let answers = logged(log)
        try await s.step("Press ↑ twice, back to rows already answered") {
            s.user.pressInFocus(String(Arrow.up), [], in: window)
            s.user.pressInFocus(String(Arrow.up), [], in: window)
        } expect: {
            try requireSelected("alpha_one", in: window, s: s)
            try requireDetail("alpha_one", in: window, s: s, oneDetail)
            try requireDetail("alpha_two", in: window, s: s, twoRow)
            try ScenarioCheckFailure.requireEqual(try listWidth(in: window, s: s), width, "the list's width")
        }

        try await s.step("Press Return to insert the row") {
            s.user.type("\n", in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(
                try s.ui.editorText(in: window).string,
                "import os\n" + source + "alpha_one",
                "the text with the row and its auto-import"
            )
            try requireLogged(in: log, answers)
        }
    }

    private static func logged(_ log: URL) -> [String] {
        ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    private static func requireLogged(in log: URL, _ expected: [String]) throws(ScenarioCheckFailure) {
        try ScenarioCheckFailure.requireEqual(logged(log), expected, "the server's resolve log")
    }

    private static func requireDetail(
        _ name: String,
        in window: NSWindow,
        s: ScenarioContext,
        _ expected: String
    ) throws(ScenarioCheckFailure) {
        let row = try s.ui.drawnRow(name, inListLabeled: "Completions", in: window)
        try ScenarioCheckFailure.requireEqual(row.value ?? "", expected, "the detail of \(name)")
    }

    private static func requireSelected(
        _ name: String,
        in window: NSWindow,
        s: ScenarioContext
    ) throws(ScenarioCheckFailure) {
        let selected = (s.ui.drawnRows(inListLabeled: "Completions", in: window) ?? [])
            .filter { $0.object.isAccessibilitySelected?() == true }
            .map(\.name)
        try ScenarioCheckFailure.requireEqual(selected, [name], "the selected row")
    }

    private static func listWidth(in window: NSWindow, s: ScenarioContext) throws(ScenarioCheckFailure) -> CGFloat {
        let list = s.ui.views(in: window).first {
            $0.accessibilityRole() == .list && $0.accessibilityLabel() == "Completions"
        }
        return try s.found(list, "the completion list").frame.width
    }

    /// A language server that answers completions without details and sends them through resolve.
    private static let script = #"""
        #!/usr/bin/python3
        import json
        import os
        import sys
        import time

        LOG = os.path.join(os.path.dirname(os.path.abspath(sys.argv[0])), 'resolve.log')
        IMPORT = {'range': {'start': {'line': 0, 'character': 0}, 'end': {'line': 0, 'character': 0}},
                  'newText': 'import os\n'}
        DETAILS = {'alpha_one': 'def alpha_one() -> int',
                   'alpha_two': 'def alpha_two(\n    name: str,\n) -> str',
                   'alpha_lag': 'def alpha_lag() -> None'}


        def read():
            headers = {}
            while True:
                line = sys.stdin.buffer.readline()
                if not line:
                    return None
                line = line.strip()
                if not line:
                    break
                name, _, value = line.partition(b':')
                headers[name.strip().lower()] = value.strip()
            return json.loads(sys.stdin.buffer.read(int(headers[b'content-length'])))


        def send(message):
            message['jsonrpc'] = '2.0'
            body = json.dumps(message).encode('utf-8')
            sys.stdout.buffer.write(b'Content-Length: %d\r\n\r\n' % len(body) + body)
            sys.stdout.buffer.flush()


        def note(text):
            with open(LOG, 'a') as log:
                log.write(text + '\n')


        while True:
            message = read()
            if message is None:
                break
            method = message.get('method')
            ident = message.get('id')
            params = message.get('params') or {}
            if method == 'initialize':
                send({'id': ident, 'result': {'capabilities': {
                    'textDocumentSync': {'openClose': True, 'change': 1},
                    'completionProvider': {'resolveProvider': True},
                }}})
            elif method == 'textDocument/completion':
                send({'id': ident, 'result': {'isIncomplete': False, 'items': [
                    {'label': label, 'kind': 3, 'sortText': str(order), 'data': {'label': label}}
                    for order, label in enumerate(DETAILS)
                ]}})
            elif method == 'completionItem/resolve':
                label = params['label']
                note('asked ' + label)
                if label == 'alpha_lag' and not os.path.exists(LOG + '.lagged'):
                    open(LOG + '.lagged', 'w').close()
                    time.sleep(1.5)
                params['detail'] = DETAILS[label]
                if label == 'alpha_one':
                    params['additionalTextEdits'] = [IMPORT]
                note('answered ' + label)
                send({'id': ident, 'result': params})
            elif method == 'shutdown':
                send({'id': ident, 'result': None})
            elif method == 'exit':
                break
            elif ident is not None and method is not None:
                send({'id': ident, 'error': {'code': -32601, 'message': method + ' not supported'}})
        """#
}
