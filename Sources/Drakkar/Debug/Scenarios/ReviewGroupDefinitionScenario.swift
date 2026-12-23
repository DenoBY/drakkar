#if DEBUG
import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// Go to definition in Review of a workspace of a folder of several repositories.
///
/// `market` holds backend, a Python project with its `pyproject.toml`, and frontend. A workspace of both changes
/// backend's `app/main.py` and moves `make_shop` down in `lib/models.py`. Review of the workspace starts the server
/// in the workspace's backend, not in the main folder, and ⌘-click on `make_shop` shows the workspace's
/// `models.py` with the cursor on its definition.
///
/// The server is a stand-in named `pyright-langserver` (``LanguageServerScenario/installServer(root:servers:script:)``)
/// that looks for a definition in the `.py` files under its root and writes its root and folder to
/// ``startsFile``: rooted at the main folder, it would answer with the main folder's `make_shop`.
enum ReviewGroupDefinitionScenario {
    static let rootName = "market"
    static let name = "orders"
    static let app = "backend/app/main.py"
    static let models = "backend/lib/models.py"
    static let committed = [
        "pyproject.toml": "[project]\nname = \"backend\"\n",
        "app/main.py": "from lib.models import make_shop\n\nmake_shop()\n",
        "lib/models.py": "def make_shop():\n    return {}\n",
    ]
    static let shopLine = "shop = make_shop()"
    static let changed = [
        "app/main.py": "from lib.models import make_shop\n\n\(shopLine)\nprint(shop)\n",
        "lib/models.py": "class Shop:\n    pass\n\n\ndef make_shop():\n    return Shop()\n",
    ]
    /// `make_shop` on the third line of the new `main.py`.
    static let makeShop = DiffTextMatch(line: .new(3), range: 7..<16)
    /// `def make_shop` in the workspace's `models.py`, one-based; the main folder's is on the first.
    static let makeShopDefinition = 5
    /// Where the stand-in writes a line `<root>\t<folder>` for each start, in the scenario's root.
    static let startsFile = "lsp-starts.txt"

    static let scenario = Scenario(
        block: .review,
        covers: ScenarioPaths(
            "Sources/DrakkarServices/LSP/LanguageServerPool.swift",
            "Sources/DrakkarModel/LSP/ProjectRoot.swift",
            "Sources/DrakkarHost/LSP/LanguageServerService.swift",
            "Sources/DrakkarState/Files/FileLanguageServers+Review.swift",
            "Sources/DrakkarState/Files/FileLanguageServers.swift",
            "Sources/DrakkarState/Files/FileLanguageServers+Features.swift",
            "Sources/DrakkarState/Review/ReviewStore+Projects.swift",
            "Sources/DrakkarUI/Review/ReviewDiffTabView.swift",
            "Sources/DrakkarUI/Review/ReviewDiffTabView+Definitions.swift",
            "Sources/Drakkar/Debug/Scenarios/ReviewDefinitionScenario.swift",
        ),
        summary:
            "Review of a workspace of backend and frontend starts the server in the workspace's backend, its "
            + "pyproject.toml's folder; ⌘-click shows the definition in the workspace's changed file"
    ) { s in
        let root = try await s.prepare(
            "Make \(rootName) without git, holding backend with pyproject.toml and frontend; a stand-in pyright"
        ) {
            try LanguageServerScenario.installServer(
                root: s.root.url,
                servers: ["python": "pyright-langserver"],
                script: script
            )
            let backend = try await s.disk.makeGitRepository("\(rootName)/backend")
            try await s.disk.commit("Add the shop", writing: committed, in: backend)
            let frontend = try await s.disk.makeGitRepository("\(rootName)/frontend")
            try await s.disk.commit("Add the readme", writing: ["README.md": "# frontend\n"], in: frontend)
            return backend.deletingLastPathComponent()
        }
        var opened: NSWindow?
        try await s.step("Open \(rootName) as Finder hands a folder over") {
            s.user.openFromFinder(root)
        } expect: {
            let project = try s.ui.project(at: root)
            try s.check(project.repository.isMultiRepo, "several repositories", got: "\(project.repository)")
            opened = try s.ui.projectWindow(of: root)
        }
        let window = try s.found(opened, "the window of \(rootName)")
        let project = try s.ui.project(at: root)
        let backend = try await newWorkspace(project: project, window: window, s: s)

        try await s.prepare("The workspace's claude changes backend's main.py and models.py") {
            for (file, text) in changed { try s.disk.write(text, to: file, in: backend) }
        }
        let workspace = try s.found(project.workspaces.first { $0.record.groupID != nil }, "the workspace")
        try await s.step("Right-click the \(workspace.name) row") {
            try s.user.rightClick(try s.ui.workspaceRow(workspace.name, in: window))
        } expect: {
            _ = try s.ui.menuItem("Review", in: window)
        }
        try await s.step("Click Review", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("Review", in: window))
        } expect: {
            _ = try s.ui.changedFileRow(app, in: window)
            _ = try s.ui.changedFileRow(models, in: window)
        }

        let files = try s.ui.files(of: project)
        try await s.step("Click \(app) in CHANGED FILES") {
            try s.user.press(try s.ui.changedFileRow(app, in: window))
        } expect: {
            try ReviewDefinitionScenario.requireShown(app, in: window, s: s)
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
            try ScenarioCheckFailure.requireEqual(
                files.languages.reviewServerStatus,
                .ready("pyright"),
                "the server's state"
            )
            _ = try ReviewDefinitionScenario.middle(of: makeShop, in: window, s: s)
            let starts = ((try? s.disk.read(startsFile, in: s.root.url)) ?? "").split(separator: "\n")
            try s.check(!starts.isEmpty, "the server started", got: "no start")
            for start in starts {
                for folder in start.split(separator: "\t") {
                    try s.check(
                        MultiRepoScenario.same(URL(filePath: String(folder)), backend),
                        "the server's root and folder \(backend.path(percentEncoded: false))",
                        got: String(folder)
                    )
                }
            }
        }

        try await s.step("⌘-click make_shop in “\(shopLine)”") {
            try s.user.click(
                at: try ReviewDefinitionScenario.middle(of: makeShop, in: window, s: s),
                modifiers: .command,
                in: window
            )
        } expect: {
            try s.check(project.viewState.isChangesPanelShown, "the Changes panel", got: "hidden")
            try ReviewDefinitionScenario.requireShown(models, in: window, s: s)
            let diff = try s.ui.diffView(in: window)
            let picked = diff.pick?.rows.map(\.newNumber)
            try ScenarioCheckFailure.requireEqual(picked, [makeShopDefinition], "the line of the cursor")
        }
        await s.shot("definition", of: window)
    }

    /// ⌘N, backend and frontend checked, the branch named, Create workspace: the workspace's backend.
    static func newWorkspace(project: ProjectStore, window: NSWindow, s: ScenarioContext) async throws -> URL {
        let title = "New workspace"
        try await s.step("Press ⌘N (New workspace)") {
            try s.user.press("n", .command, in: window)
        } expect: {
            _ = try s.ui.requireDialog(title, in: window)
        }
        for name in ["backend", "frontend"] {
            try await s.step("Check \(name)") {
                let dialog = try s.ui.requireDialog(title, in: window)
                try s.user.press(try MultiRepoWorkspaceScenario.projectRow(name, in: dialog, s: s))
            } expect: {
                let dialog = try s.ui.requireDialog(title, in: window)
                let row = try MultiRepoWorkspaceScenario.projectRow(name, in: dialog, s: s)
                try s.check(row.accessibilityValue() as? Bool == true, "\(name) checked", got: "not checked")
            }
        }
        try await MultiRepoWorkspaceScenario.typeBranchName(name, title: title, in: window, s: s) { _ in }

        var made: URL?
        try await s.step("Click Create workspace", within: .seconds(40)) {
            let dialog = try s.ui.requireDialog(title, in: window)
            try s.user.press(try s.ui.button("Create workspace", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog(title, in: window) == nil, "the form closed", got: "still open")
            let workspace = try s.found(
                project.workspaces.first { $0.record.groupID != nil },
                "a workspace of the folder"
            )
            try s.check(!project.isPreparing(workspace), "\(workspace.name) made", got: "still being made")
            let group = try s.found(project.groups.workspaceGroup(of: workspace), "its record")
            let member = try s.found(group.members.first { $0.project.lastPathComponent == "backend" }, "backend")
            try s.check(
                MultiRepoScenario.same(member.worktree.deletingLastPathComponent(), group.folder),
                "backend's worktree in the workspace's folder",
                got: member.worktree.path(percentEncoded: false)
            )
            made = member.worktree
        }
        return try s.found(made, "the workspace's backend")
    }

    /// A language server that looks for the `def` or `class` of a name in the `.py` files under its root.
    static let script = #"""
        #!/usr/bin/python3
        import json
        import os
        import re
        import sys
        from urllib.parse import quote, unquote, urlparse

        docs = {}
        root = os.getcwd()
        starts = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(sys.argv[0]))), '\#(startsFile)')


        \#(LanguageServerScenario.pythonRPC)


        def sources():
            for folder, folders, names in os.walk(root):
                folders[:] = sorted(name for name in folders if not name.startswith('.'))
                for name in sorted(names):
                    if name.endswith('.py'):
                        path = os.path.join(folder, name)
                        uri = 'file://' + quote(path)
                        if uri in docs:
                            yield uri, docs[uri]
                        else:
                            with open(path, encoding='utf-8') as source:
                                yield uri, source.read()


        def definition(uri, position):
            rows = docs.get(uri, '').split('\n')
            if position['line'] >= len(rows):
                return []
            line = rows[position['line']]
            start = position['character']
            while start > 0 and (line[start - 1].isalnum() or line[start - 1] == '_'):
                start -= 1
            word = re.match(r'\w+', line[start:])
            if not word:
                return []
            pattern = re.compile(r'^\s*(?:def|class)\s+(' + re.escape(word.group()) + r')\b')
            for other, text in sources():
                for row, code in enumerate(text.split('\n')):
                    found = pattern.match(code)
                    if found:
                        place = {'start': {'line': row, 'character': found.start(1)},
                                 'end': {'line': row, 'character': found.end(1)}}
                        return [{'uri': other, 'range': place}]
            return []


        \#(LanguageServerScenario.pythonLoopHead)
            if method == 'initialize':
                if params.get('rootUri'):
                    root = unquote(urlparse(params['rootUri']).path)
                with open(starts, 'a', encoding='utf-8') as record:
                    record.write(root + '\t' + os.getcwd() + '\n')
                capabilities = {'textDocumentSync': {'openClose': True, 'change': 1}, 'definitionProvider': True}
                send({'id': ident, 'result': {'capabilities': capabilities}})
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
