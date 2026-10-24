import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// A language server in Files: a Python file opened, the yellow bar asks before the project's servers run; Start starts it, the status
/// bar names it, its colours lie over tree-sitter's, Go to definition from the editor's menu moves the caret to
/// what the server answers, and typing keeps the server's colours where the edit did not reach until it answers.
///
/// The server is a stand-in: `<root>/support/lsp.json` points Python at a small Python script named
/// `pyright-langserver`, which answers every definition with `greet` on line 2 of the same file and
/// colours every word holding `greet` as a library class, a keyword to the editor; tree-sitter alone
/// would colour the one after `def` as a function and the call plain.
enum LanguageServerScenario {
    static let file = "app.py"
    static let source = "import os\ndef greet(name):\n    return name\n\n\ngreet(os.sep)\n"
    /// Where the stand-in's definition is, zero-based: `greet` on the second line.
    static let definition = BufferPosition(line: 1, column: 4)
    static let question = "Start them for this project?"

    static let scenario = Scenario(
        block: .files,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Files/EditorLanguageController.swift",
            "Sources/DrakkarUI/Files/DefinitionLinkController.swift",
            "Sources/DrakkarUI/Files/FilesBars.swift",
            "Sources/DrakkarUI/Files/FilesStatusBar.swift",
            "Sources/DrakkarUI/Files/CodeTextView.swift",
            "Sources/DrakkarUI/Files/FilesWorkArea.swift",
            "Sources/DrakkarUI/Files/EditorPane.swift",
            "Sources/DrakkarUI/Files/CodeGutter.swift",
            "Sources/DrakkarState/Files/EditorDocument.swift",
            "Sources/DrakkarUI/Components/PopupMenu.swift",
            "Sources/DrakkarState/Files/FilesStore.swift",
            "Sources/DrakkarState/Files/FilesStore+Language.swift",
            "Sources/DrakkarState/Files/FilesStore+Navigation.swift",
            "Sources/DrakkarState/Files/DefinitionLink.swift",
            "Sources/DrakkarState/Files/ServerCrashes.swift",
            "Sources/DrakkarState/Files/FilesServices.swift",
            "Sources/DrakkarState/Project/ProjectStore+LanguageServers.swift",
        ),
        summary:
            "Language server: a .py file asks “Start them for this project?”; Start runs it, its colours show, Go to definition moves"
    ) { s in
        let repo = try await s.prepare("Make shop with app.py and a stand-in pyright in the scenario's lsp.json") {
            try installServer(root: s.root.url)
            let repo = try await s.disk.makeGitRepository("shop")
            try await s.disk.commit("Add the app", writing: [file: source], in: repo)
            return repo
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)

        try await s.step("Press ⌘4 (Files)") {
            try s.user.press("4", .command, in: window)
        } expect: {
            _ = try s.ui.treeRow(file, in: window)
        }

        let mode = try s.ui.files(of: project)
        try await s.step("Click \(file) in the tree") {
            try s.user.press(try s.ui.treeRow(file, in: window))
        } expect: {
            let active = try s.found(mode.active, "a file open")
            try ScenarioCheckFailure.requireEqual(active.path, file, "the open file")
            try ScenarioCheckFailure.requireEqual(active.languageStatus, .off("pyright"), "the server's state")
            _ = try s.ui.serverQuestion(in: window)
            _ = try s.ui.label("pyright · off", in: window)
        }
        await s.shot("asks", of: window)

        try await s.step("Click Start") {
            try s.user.press(try s.ui.button("Start", in: window, inside: try s.ui.serverQuestion(in: window)))
        } expect: {
            try s.check((try? s.ui.serverQuestion(in: window)) == nil, "the question gone", got: "still asked")
            let active = try s.found(mode.active, "the open file")
            try ScenarioCheckFailure.requireEqual(active.languageStatus, .ready("pyright"), "the server's state")
            _ = try s.ui.label("pyright", in: window)
        }
        await s.shot("started", of: window)

        try await s.step("Wait for the server's colours") {
        } expect: {
            let editor = try s.ui.editorText(in: window)
            try requireRole(.keyword, of: "greet(name", in: editor, s: s)
            try requireRole(.keyword, of: "greet(os", in: editor, s: s)
        }

        try await s.step("Right-click the code") {
            try s.user.rightClick(try s.ui.editorText(in: window))
        } expect: {
            _ = try s.ui.menuItem("Go to definition", in: window)
        }

        try await s.step("Click Go to definition") {
            try s.user.press(try s.ui.menuItem("Go to definition", in: window))
        } expect: {
            let active = try s.found(mode.active, "the open file")
            try ScenarioCheckFailure.requireEqual(active.path, file, "the file of the definition")
            try ScenarioCheckFailure.requireEqual(active.caret, definition, "the caret")
        }
        await s.shot("definition", of: window)

        try await s.step("Type “x” before greet") {
            s.user.type("x", in: window)
        } expect: {
            let editor = try s.ui.editorText(in: window)
            // The edit touched the name: its colour waits for the server, tree-sitter's shows meanwhile;
            // the call further down keeps the server's.
            try requireRole(.function, of: "xgreet", in: editor, s: s)
            try requireRole(.keyword, of: "greet(os", in: editor, s: s)
        }

        try await s.step("Wait for the server's answer") {
        } expect: {
            let editor = try s.ui.editorText(in: window)
            try requireRole(.keyword, of: "xgreet", in: editor, s: s)
            try requireRole(.keyword, of: "greet(os", in: editor, s: s)
        }
        await s.shot("coloured", of: window)
    }

    private static func requireRole(_ role: SyntaxRole, of piece: String, in editor: NSTextView, s: ScenarioContext)
        throws(ScenarioCheckFailure)
    {
        let found = try s.ui.syntaxRole(of: piece, in: editor)
        try s.check(found == role, "“\(piece)” coloured as \(role)", got: found.map { "\($0)" } ?? "plain")
    }

    /// Writes the stand-in server and the scenario's `lsp.json` pointing Python at it.
    private static func installServer(root: URL) throws {
        let manager = FileManager.default
        let bin = root.appending(path: "bin", directoryHint: .isDirectory)
        try manager.createDirectory(at: bin, withIntermediateDirectories: true)
        let server = bin.appending(path: "pyright-langserver")
        try Data(script.utf8).write(to: server)
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: server.path(percentEncoded: false))
        let config: [String: Any] = [
            "servers": ["python": ["command": [server.path(percentEncoded: false), "--stdio"]]]
        ]
        let support = root.appending(path: "support", directoryHint: .isDirectory)
        try manager.createDirectory(at: support, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: config, options: [.sortedKeys])
            .write(to: support.appending(path: "lsp.json"))
    }

    /// A language server in a few lines.
    ///
    /// It starts, keeps quiet about the files it is told of, answers every definition with `greet`
    /// on line 2 of the same file and colours every word holding `greet`. Colours after the first
    /// wait a second and a half, so a scenario sees the editor before they come.
    static let script = #"""
        #!/usr/bin/python3
        import json
        import re
        import sys
        import time

        docs = {}
        coloured = False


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
                    'definitionProvider': True,
                    'semanticTokensProvider': {'full': True, 'legend': {
                        'tokenTypes': ['class'], 'tokenModifiers': ['defaultLibrary']}},
                }}})
            elif method == 'textDocument/didOpen':
                docs[params['textDocument']['uri']] = params['textDocument']['text']
            elif method == 'textDocument/didChange':
                docs[params['textDocument']['uri']] = params['contentChanges'][-1]['text']
            elif method == 'textDocument/semanticTokens/full':
                if coloured:
                    time.sleep(1.5)
                coloured = True
                data = []
                last = (0, 0)
                for row, line in enumerate(docs.get(params['textDocument']['uri'], '').split('\n')):
                    for word in re.finditer(r'\w*greet\w*', line):
                        start = word.start() - (last[1] if row == last[0] else 0)
                        data += [row - last[0], start, len(word.group()), 0, 1]
                        last = (row, word.start())
                send({'id': ident, 'result': {'data': data}})
            elif method == 'textDocument/definition':
                place = {'start': {'line': 1, 'character': 4}, 'end': {'line': 1, 'character': 9}}
                send({'id': ident, 'result': [{'uri': params['textDocument']['uri'], 'range': place}]})
            elif method == 'shutdown':
                send({'id': ident, 'result': None})
            elif method == 'exit':
                break
            elif ident is not None and method is not None:
                send({'id': ident, 'error': {'code': -32601, 'message': method + ' not supported'}})
        """#
}

extension UIProbe {
    /// The yellow bar of Files that asks before a project's language servers run.
    func serverQuestion(in window: NSWindow) throws(ScenarioCheckFailure) -> NSView {
        let label = views(in: window).compactMap { $0 as? NSTextField }.first { label in
            label.stringValue.hasSuffix(LanguageServerScenario.question)
        }
        guard let bar = label?.superview else {
            throw ScenarioCheckFailure(
                expected: "the bar “… \(LanguageServerScenario.question)”",
                actual: summary(of: window)
            )
        }
        return bar
    }
}
