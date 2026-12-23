#if DEBUG
import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// A language server in Files: its colours, marks, messages and definitions over tree-sitter's.
///
/// A Python file opened, the yellow bar asks before the project's servers run; Start starts it, the status
/// bar names it, its colours lie over tree-sitter's, an unused parameter is faded and a deprecated call struck
/// through, the pointer over either shows the server's messages, Go to definition from the editor's menu moves
/// the caret to what the server answers, and typing keeps the server's colours and marks where the edit did not
/// reach until it answers; a used parameter loses its fade, and in a longer file the pointer shows the messages
/// after scrolling too. A PHP class, the one of the approved design, is drawn in Darcula's colours and styles
/// with indent guides from the first level and the right margin after column 120; its unused variable and
/// the members nothing in the project uses are faded with a message of their own, while a used constant,
/// the constructor and a method with an attribute are not.
///
/// The server is a stand-in: `<root>/support/lsp.json` points Python at a small Python script named
/// `pyright-langserver`, which answers every definition with `greet` on line 2 of the same file and
/// colours every word holding `greet` as a library class, a keyword to the editor; tree-sitter alone
/// would colour the one after `def` as a function and the call plain. It flags `unused` as unused
/// while the word is in the file once (`$unused` in PHP), every `getcwdu` as deprecated, with a second
/// message on it, and the first `name` with a hint without a tag, which the editor does not show. The same
/// script, named `intelephense`, serves PHP: it lists the constants and functions of a class and finds the
/// other places that write a name, so the project never uses `LOCK_NOWAIT`, `oldLock` and `dispatch`;
/// `oldLock` is deprecated, and a `private const` is unused from `private` to `;`, as intelephense marks it.
enum LanguageServerScenario {
    static let file = "app.py"
    static let source = "import os\ndef greet(name, unused):\n    return name\n\n\ngreet(os.getcwdu())\n"
    /// A file taller than the editor, the deprecated call on its last line.
    static let longFile = "long.py"
    static let longSource =
        "import os\n" + (1...80).map { "print(\($0))\n" }.joined() + "print(os.getcwdu())\n"
    static let unusedMessage = "Symbol 'unused' is declared but not used."
    static let deprecatedMessages = "'getcwdu' is deprecated.\nUse os.getcwd() instead."
    /// Where the stand-in's definition is, zero-based: `greet` on the second line.
    static let definition = BufferPosition(line: 1, column: 4)
    static let question = "Start them for this project?"
    static let phpFile = "JobUtils.php"
    /// The class of the approved design's editor: guides inside its blocks, a line past the right margin,
    /// a doc block with its tags, a variable nothing reads, members the project never uses.
    static let phpSource = #"""
        <?php

        namespace App\Helpers;

        class JobUtils
        {
            public const LOCK_INFINITE = -1;
            public const LOCK_NOWAIT = 0;

            public function __construct(private int $timeout) {}

            /** @deprecated Use lockInfo() */
            public function oldLock(): void {}

            #[Route('/jobs/lock')]
            public function lockInfo(): int
            {
                return self::LOCK_INFINITE;
            }

            /**
             * Resolves the service class.
             * @param Shop|string $shopOrType The shop or its type
             * @template T
             * @return class-string<T>
             */
            #[Pure]
            public static function serviceClass($shopOrType): string
            {
                $unused = 1;
                $type = is_string($shopOrType) ? $shopOrType : $shopOrType->type;

                return match ($type) {
                    Shop::TYPE_SHOPIFY => ShopifyService::class,
                    default => throw new \RuntimeException('No service class for the shop type ' . $type . ', add it to JobUtils::serviceClass()'),
                };
            }

            public function dispatch(Shop $shop): void
            {
                $class = self::serviceClass($shop);
                (new $class(shop: $shop, timeout: $this->timeout))->run();
            }
        }

        """#
    /// A piece of the PHP class, the text before it that finds it, and the colour and style it must have.
    struct PHPLook {
        let piece: String
        let after: String
        let role: SyntaxRole?
        let style: SyntaxStyle

        init(_ piece: String, _ after: String, _ role: SyntaxRole?, _ style: SyntaxStyle) {
            self.piece = piece
            self.after = after
            self.role = role
            self.style = style
        }
    }

    static let phpLooks: [PHPLook] = [
        PHPLook("<?php", "", .keyword, []), PHPLook("namespace", "", .keyword, []),
        PHPLook(";", "Helpers", .keyword, []),
        PHPLook("Resolves", "", .docComment, .italic), PHPLook("@param", "", .docTag, [.bold, .italic, .underline]),
        PHPLook("Shop|string", "@param ", .text, .italic), PHPLook("$shopOrType", "string ", .variable, .italic),
        PHPLook("T", "@template ", .docTemplate, .italic), PHPLook("#[", "", .metadata, []),
        PHPLook("serviceClass", "function ", .function, []), PHPLook("$unused", "", .variable, []),
        PHPLook(";", "$unused = 1", .keyword, []),
        PHPLook("is_string", "", .function, []), PHPLook("TYPE_SHOPIFY", "", .variable, .italic),
        PHPLook("serviceClass", "self::", .function, .italic), PHPLook("shop", "new $class(", .namedArgument, []),
        PHPLook("$this", "", .selfReference, []),
    ]
    static let unusedVariable = "Symbol '$unused' is declared but not used."
    static let unusedConstant = "Constant 'LOCK_NOWAIT' is never used in the project"
    static let oldLockMessages = "'oldLock' is deprecated.\nMethod 'oldLock' is never used in the project"
    static let privateConstant = "private const LOCK_SECRET = 3;"
    static let unusedPrivate = "Symbol 'LOCK_SECRET' is declared but not used."

    static let scenario = Scenario(
        block: .files,
        covers: ScenarioPaths(
            "Sources/DrakkarModel/LSP/",
            "Sources/DrakkarModel/JSON/",
            "Sources/DrakkarUI/Files/EditorLanguageController.swift",
            "Sources/DrakkarUI/Files/DefinitionLinkController.swift",
            "Sources/DrakkarUI/Files/FilesBars.swift",
            "Sources/DrakkarUI/Files/FilesStatusBar.swift",
            "Sources/DrakkarUI/Files/CodeTextView.swift",
            "Sources/DrakkarUI/Files/CodeTextView+Drawing.swift",
            "Sources/DrakkarUI/Files/CodeTextView+Menu.swift",
            "Sources/DrakkarUI/Files/CodeTextViewCommands.swift",
            "Sources/DrakkarUI/Files/CodeGuides.swift",
            "Sources/DrakkarCore/Highlight/Queries/SyntaxQueries+PHP.swift",
            "Sources/DrakkarCore/Highlight/Queries/SyntaxQueries+Docs.swift",
            "Sources/DrakkarUI/Files/CodeMark.swift",
            "Sources/DrakkarUI/Files/FilesWorkArea.swift",
            "Sources/DrakkarUI/Files/EditorPane.swift",
            "Sources/DrakkarUI/Files/CodeGutter.swift",
            "Sources/DrakkarState/Files/EditorDocument.swift",
            "Sources/DrakkarUI/Components/PopupMenu.swift",
            "Sources/DrakkarUI/Components/MenuItem.swift",
            "Sources/DrakkarUI/Components/MenuOutline.swift",
            "Sources/DrakkarUI/Components/MenuParts.swift",
            "Sources/DrakkarUI/Components/MenuRowView.swift",
            "Sources/DrakkarUI/Components/MenuSearchRow.swift",
            "Sources/DrakkarState/Files/FilesStore.swift",
            "Sources/DrakkarState/Files/FileLanguageServers.swift",
            "Sources/DrakkarState/Files/FileLanguageServers+Usage.swift",
            "Sources/DrakkarCore/LSP/ProjectUsage.swift",
            "Sources/DrakkarCore/LSP/MemberSyntax.swift",
            "Sources/DrakkarCore/LSP/DeclarationNames.swift",
            "Sources/DrakkarCore/LSP/DocumentSymbols.swift",
            "Sources/DrakkarServices/LSP/LanguageServer.swift",
            "Sources/DrakkarState/Files/FilesStore+Caret.swift",
            "Sources/DrakkarState/Files/DefinitionLink.swift",
            "Sources/DrakkarCore/LSP/RestartPolicy.swift",
            "Sources/DrakkarState/Files/FilesServices.swift",
            "Sources/DrakkarState/Project/ProjectStore+LanguageServers.swift",
        ),
        summary:
            "Language server: a .py file asks “Start them for this project?”; Start runs it, its colours and marks show, Go to definition moves"
    ) { s in
        let repo = try await s.prepare(
            "Make shop with app.py, JobUtils.php and stand-ins for pyright and intelephense in the scenario's lsp.json"
        ) {
            try installServer(root: s.root.url)
            let repo = try await s.disk.makeGitRepository("shop")
            try await s.disk.commit(
                "Add the app",
                writing: [file: source, longFile: longSource, phpFile: phpSource],
                in: repo
            )
            return repo
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)

        try await s.step("Press ⇧⌘E (Files)") {
            try s.user.press("e", [.command, .shift], in: window)
        } expect: {
            _ = try s.ui.treeRow(file, in: window)
        }

        let mode = try s.ui.files(of: project)
        try await s.step("Click \(file) in the tree") {
            try s.user.press(try s.ui.treeRow(file, in: window))
        } expect: {
            let active = try s.found(mode.active, "a file open")
            try ScenarioCheckFailure.requireEqual(active.path, file, "the open file")
            try ScenarioCheckFailure.requireEqual(active.languageServer.status, .off("pyright"), "the server's state")
            _ = try s.ui.serverQuestion(in: window)
            _ = try s.ui.label("pyright · off", in: window)
        }
        await s.shot("asks", of: window)

        try await s.step("Click Start") {
            try s.user.press(try s.ui.button("Start", in: window, inside: try s.ui.serverQuestion(in: window)))
        } expect: {
            try s.check((try? s.ui.serverQuestion(in: window)) == nil, "the question gone", got: "still asked")
            let active = try s.found(mode.active, "the open file")
            try ScenarioCheckFailure.requireEqual(active.languageServer.status, .ready("pyright"), "the server's state")
            _ = try s.ui.label("pyright", in: window)
        }
        await s.shot("started", of: window)

        try await s.step("Wait for the server's colours") {
        } expect: {
            let editor = try s.ui.editorText(in: window)
            try requireRole(.keyword, of: "greet(name", in: editor, s: s)
            try requireRole(.keyword, of: "greet(os", in: editor, s: s)
        }

        try await s.step("Wait for the server's diagnostics") {
        } expect: {
            try requireMarks(in: try s.ui.editorText(in: window), unused: true, s: s)
        }

        try await s.step("Point at “unused”") {
            try hover(over: "unused", in: window, s: s)
        } expect: {
            let editor = try s.ui.editorText(in: window)
            try ScenarioCheckFailure.requireEqual(editor.toolTip, unusedMessage, "the tooltip")
        }

        try await s.step("Point at “name”, which has only a hint without a tag") {
            try hover(over: "name", in: window, s: s)
        } expect: {
            let editor = try s.ui.editorText(in: window)
            try ScenarioCheckFailure.requireEqual(editor.toolTip, nil, "the tooltip")
        }

        try await s.step("Point at “getcwdu”") {
            try hover(over: "getcwdu", in: window, s: s)
        } expect: {
            let editor = try s.ui.editorText(in: window)
            try ScenarioCheckFailure.requireEqual(editor.toolTip, deprecatedMessages, "the tooltip")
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
            // The marks after the edit moved with their text.
            try requireMarks(in: editor, unused: true, s: s)
        }

        try await s.step("Wait for the server's answer") {
        } expect: {
            let editor = try s.ui.editorText(in: window)
            try requireRole(.keyword, of: "xgreet", in: editor, s: s)
            try requireRole(.keyword, of: "greet(os", in: editor, s: s)
            try requireMarks(in: editor, unused: true, s: s)
        }
        await s.shot("coloured", of: window)

        try await s.step("Use the parameter: a new line “name = unused” in greet") {
            s.user.pressInFocus(String(Arrow.right), .command, in: window)
            s.user.type("\nname = unused", in: window)
        } expect: {
            let editor = try s.ui.editorText(in: window)
            try s.check(editor.string.contains("    name = unused\n"), "the new line", got: editor.string)
            try requireMarks(in: editor, unused: false, s: s)
        }
        await s.shot("used", of: window)

        try await s.step("Click \(longFile) in the tree") {
            try s.user.press(try s.ui.treeRow(longFile, in: window))
        } expect: {
            let active = try s.found(mode.active, "a file open")
            try ScenarioCheckFailure.requireEqual(active.path, longFile, "the open file")
            let editor = try s.ui.editorText(in: window)
            try requireStruck("getcwdu", in: editor, s: s)
            let clip = try FilesWideLineScenario.scrollView(of: editor).contentView
            let call = clip.convert(try FilesWideLineScenario.frame(of: "getcwdu", in: editor), from: editor)
            try s.check(!clip.bounds.intersects(call), "“getcwdu” below the editor at \(call)", got: "\(clip.bounds)")
        }

        try await s.step("Scroll the editor to the end of \(longFile)") {
            let scroll = try FilesWideLineScenario.scrollView(of: try s.ui.editorText(in: window))
            let middle = scroll.convert(NSPoint(x: scroll.bounds.midX, y: scroll.bounds.midY), to: nil)
            try s.user.scroll(at: middle, by: NSSize(width: 0, height: 10_000), in: window)
        } expect: {
            let editor = try s.ui.editorText(in: window)
            let clip = try FilesWideLineScenario.scrollView(of: editor).contentView
            let call = clip.convert(try FilesWideLineScenario.frame(of: "getcwdu", in: editor), from: editor)
            try s.check(clip.bounds.contains(call), "“getcwdu” on screen at \(call)", got: "\(clip.bounds)")
        }

        try await s.step("Point at “getcwdu”") {
            try hover(over: "getcwdu", in: window, s: s)
        } expect: {
            let editor = try s.ui.editorText(in: window)
            try ScenarioCheckFailure.requireEqual(editor.toolTip, deprecatedMessages, "the tooltip")
        }
        await s.shot("long", of: window)

        // The whole class and the right margin after column 120 on screen.
        try await s.useWholeScreen(window)
        try await s.step("Click \(phpFile) in the tree") {
            try s.user.press(try s.ui.treeRow(phpFile, in: window))
        } expect: {
            let active = try s.found(mode.active, "a file open")
            try ScenarioCheckFailure.requireEqual(active.path, phpFile, "the open file")
            try ScenarioCheckFailure.requireEqual(
                active.languageServer.status,
                .ready("intelephense"),
                "the server's state"
            )
            let editor = try s.ui.editorText(in: window)
            for expected in phpLooks {
                let (piece, after, role, style) = (expected.piece, expected.after, expected.role, expected.style)
                let look = try s.ui.syntaxLook(of: piece, after: after, in: editor)
                try s.check(
                    look.role == role && look.style == style,
                    "“\(after + piece)”: “\(piece)” \(role.map { "\($0)" } ?? "plain") \(style.rawValue)",
                    got: "\(look.role.map { "\($0)" } ?? "plain") \(look.style.rawValue)"
                )
            }
            try requireGuides(in: editor, s: s)
            try requireFaded("$unused", in: editor, s: s)
            try requireFaded("LOCK_NOWAIT", in: editor, s: s)
            try requireFaded("dispatch", in: editor, s: s)
            try requireFaded("serviceClass", after: "function ", false, in: editor, s: s)
            try requireFaded("oldLock", in: editor, s: s)
            try requireStruck("oldLock", in: editor, s: s)
            try requireFaded("LOCK_INFINITE", false, in: editor, s: s)
            try requireFaded("__construct", false, in: editor, s: s)
            try requireFaded("lockInfo", after: "function ", false, in: editor, s: s)
        }
        await s.shot("unused", of: window)

        try await s.step("Point at “$unused”") {
            try hover(over: "$unused", in: window, s: s)
        } expect: {
            let editor = try s.ui.editorText(in: window)
            try ScenarioCheckFailure.requireEqual(editor.toolTip, unusedVariable, "the tooltip")
        }

        try await s.step("Point at “LOCK_NOWAIT”") {
            try hover(over: "LOCK_NOWAIT", in: window, s: s)
        } expect: {
            let editor = try s.ui.editorText(in: window)
            try ScenarioCheckFailure.requireEqual(editor.toolTip, unusedConstant, "the tooltip")
        }

        try await s.step("Point at “oldLock”") {
            try hover(over: "oldLock", in: window, s: s)
        } expect: {
            let editor = try s.ui.editorText(in: window)
            try ScenarioCheckFailure.requireEqual(editor.toolTip, oldLockMessages, "the tooltip")
        }

        try await s.step("Point at “LOCK_INFINITE”, which the class uses") {
            try hover(over: "LOCK_INFINITE", in: window, s: s)
        } expect: {
            let editor = try s.ui.editorText(in: window)
            try ScenarioCheckFailure.requireEqual(editor.toolTip, nil, "the tooltip")
        }

        // The server marks the whole declaration; the editor fades only the name it declares.
        try await s.pressReturnIntoEditor(in: window)

        try await s.step("Go to the end of “LOCK_NOWAIT = 0;” and type a private constant nothing uses") {
            s.user.pressInFocus(String(Arrow.up), .command, in: window)
            for _ in 0..<7 { s.user.pressInFocus(String(Arrow.down), [], in: window) }
            s.user.pressInFocus(String(Arrow.right), .command, in: window)
            s.user.type("\n" + privateConstant, in: window)
        } expect: {
            let editor = try s.ui.editorText(in: window)
            try s.check(
                editor.string.contains("    " + privateConstant + "\n"),
                "the new line",
                got: editor.string
            )
            try requireFaded("LOCK_SECRET", in: editor, s: s)
            try requireFaded("private const ", false, in: editor, s: s)
            try requireFaded(" = 3;", after: "LOCK_SECRET", false, in: editor, s: s)
        }
        await s.shot("unused-private", of: window)

        try await s.step("Point at “LOCK_SECRET”") {
            try hover(over: "LOCK_SECRET", in: window, s: s)
        } expect: {
            let editor = try s.ui.editorText(in: window)
            try ScenarioCheckFailure.requireEqual(editor.toolTip, unusedPrivate, "the tooltip")
        }
    }

    /// Requires an indent guide at column 4 of a line in the method's body and none at column 0, and the
    /// right margin after column 120 on that short line.
    private static func requireGuides(in editor: NSTextView, s: ScenarioContext) throws(ScenarioCheckFailure) {
        let line = try FilesWideLineScenario.frame(of: "        $unused", in: editor)
        let column = (try FilesWideLineScenario.frame(of: "$unused", in: editor).minX - line.minX) / 8
        let guide = Theme.Color.editorIndentGuide.nsColor
        for (place, drawn) in [(4.5, true), (0.5, false)] {
            let at = NSPoint(x: line.minX + place * column, y: line.midY)
            try s.check(
                try s.ui.draws(guide, near: at, in: editor) == drawn,
                "a guide \(drawn ? "" : "not ")drawn at column \(Int(place)) of “$unused = 1”",
                got: drawn ? "none" : "one"
            )
        }
        let margin = NSPoint(x: line.minX + 120 * column + 0.5, y: line.midY)
        try s.check(
            try s.ui.draws(Theme.Color.editorRightMargin.nsColor, near: margin, in: editor),
            "the right margin after column 120 at x \(margin.x)",
            got: "none"
        )
    }

    /// Requires every character of `word`, the first one after `context`, faded or none of them.
    private static func requireFaded(
        _ word: String,
        after context: String = "",
        _ faded: Bool = true,
        in editor: NSTextView,
        s: ScenarioContext
    ) throws(ScenarioCheckFailure) {
        let text = editor.string as NSString
        let place = text.range(of: context + word)
        try s.check(place.location != NSNotFound, "“\(context + word)” in the editor", got: editor.string)
        let range = NSRange(location: place.location + (context as NSString).length, length: (word as NSString).length)
        let faint = Theme.Color.textFaint.nsColor
        let fadedOffsets = (range.location..<NSMaxRange(range)).filter {
            s.ui.renderedColor(at: $0, in: editor) == faint
        }
        try s.check(
            fadedOffsets.count == (faded ? range.length : 0),
            "“\(word)” at \(range.location) \(faded ? "faded" : "not faded")",
            got: "\(fadedOffsets.count) of \(range.length) characters faded"
        )
    }

    /// Requires `unused` faded, or nothing faded, the rest of its line not, and `getcwdu` struck through.
    private static func requireMarks(in editor: NSTextView, unused: Bool, s: ScenarioContext)
        throws(ScenarioCheckFailure)
    {
        let faint = Theme.Color.textFaint.nsColor
        let word = (editor.string as NSString).range(of: "unused")
        for offset in [word.location - 1, word.location, NSMaxRange(word) - 1, NSMaxRange(word)] {
            let faded = s.ui.renderedColor(at: offset, in: editor) == faint
            let expected = unused && NSLocationInRange(offset, word)
            try s.check(
                faded == expected,
                "character \(offset) \(expected ? "faded" : "not faded"), “unused” at \(word.location)",
                got: faded ? "faded" : "not faded"
            )
        }
        try requireStruck("getcwdu", in: editor, s: s)
    }

    /// Requires the first `piece` struck through without a squiggle, as deprecated code short of an error is.
    private static func requireStruck(_ piece: String, in editor: NSTextView, s: ScenarioContext)
        throws(ScenarioCheckFailure)
    {
        let range = (editor.string as NSString).range(of: piece)
        try s.check(
            Set(editor.struckRanges) == [range],
            "“\(piece)” struck through at \(range)",
            got: "\(editor.struckRanges)"
        )
        try s.check(
            !editor.squiggledRanges.contains { NSIntersectionRange($0, range).length > 0 },
            "no squiggle under “\(piece)”",
            got: "\(editor.squiggledRanges)"
        )
    }

    /// Moves the mouse over the middle of the first `piece` of the editor's text.
    private static func hover(over piece: String, in window: NSWindow, s: ScenarioContext) throws(ScenarioCheckFailure)
    {
        let editor = try s.ui.editorText(in: window)
        let frame = try FilesWideLineScenario.frame(of: piece, in: editor)
        try s.user.hover(at: editor.convert(NSPoint(x: frame.midX, y: frame.midY), to: nil), in: window)
    }

    private static func requireRole(_ role: SyntaxRole, of piece: String, in editor: NSTextView, s: ScenarioContext)
        throws(ScenarioCheckFailure)
    {
        let found = try s.ui.syntaxRole(of: piece, in: editor)
        try s.check(found == role, "“\(piece)” coloured as \(role)", got: found.map { "\($0)" } ?? "plain")
    }

    /// Writes the stand-in server under the names of `servers` and the scenario's `lsp.json` pointing their languages
    /// at it.
    ///
    /// - Parameters:
    ///   - root: The scenario's root.
    ///   - servers: The name the stand-in goes by, which decides what it does, by language.
    ///   - missing: The name of a server that is not on the disk, by language.
    ///   - script: The stand-in's program.
    /// - Throws: The file error when the stand-in or `lsp.json` cannot be written.
    static func installServer(
        root: URL,
        servers: [String: String] = ["python": "pyright-langserver", "php": "intelephense"],
        missing: [String: String] = [:],
        script: String = script
    ) throws {
        let manager = FileManager.default
        let bin = root.appending(path: "bin", directoryHint: .isDirectory)
        try manager.createDirectory(at: bin, withIntermediateDirectories: true)
        var commands: [String: Any] = [:]
        for (language, name) in servers {
            let server = bin.appending(path: name)
            try Data(script.utf8).write(to: server)
            try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: server.path(percentEncoded: false))
            commands[language] = ["command": [server.path(percentEncoded: false), "--stdio"]]
        }
        for (language, name) in missing {
            commands[language] = ["command": [bin.appending(path: name).path(percentEncoded: false), "--stdio"]]
        }
        let support = root.appending(path: "support", directoryHint: .isDirectory)
        try manager.createDirectory(at: support, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["servers": commands], options: [.sortedKeys])
            .write(to: support.appending(path: "lsp.json"))
    }

    /// The part of a Python language server stand-in that speaks JSON-RPC: `read()` and `send(message)`.
    static let pythonRPC = #"""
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
        """#

    /// The head of a stand-in's main loop, `method`, `ident` and `params` in hand; `if method == …` follows.
    static let pythonLoopHead = #"""
        while True:
            message = read()
            if message is None:
                break
            method = message.get('method')
            ident = message.get('id')
            params = message.get('params') or {}
        """#

    /// The end of a stand-in's main loop: shutdown, exit and a refusal of what it does not know.
    static let pythonLoopTail = #"""
            elif method == 'shutdown':
                send({'id': ident, 'result': None})
            elif method == 'exit':
                break
            elif ident is not None and method is not None:
                send({'id': ident, 'error': {'code': -32601, 'message': method + ' not supported'}})
        """#

    /// A language server in a few lines.
    ///
    /// It starts, answers every definition with `greet` on line 2 of the same file, colours every word
    /// holding `greet` and publishes its diagnostics for every text it is told of. Colours after the
    /// first wait a second and a half, so a scenario sees the editor before they come. Named
    /// `intelephense`, it lists the classes, constants and functions of PHP and answers references
    /// with the other places that write the name. Named `typescript-language-server`, it asks to be asked about
    /// renames and answers with the imports of the moved file in its folder, read from what it was told or from the
    /// disk, in the shape the real server sends; a new name holding `slow` waits 3 s first.
    static let script = #"""
        #!/usr/bin/python3
        import json
        import os
        import re
        import sys
        import time
        from urllib.parse import unquote, urlparse

        docs = {}
        coloured = False


        \#(pythonRPC)


        def spans(text, pattern):
            for row, line in enumerate(text.split('\n')):
                for word in re.finditer(pattern, line):
                    yield {'start': {'line': row, 'character': word.start()},
                           'end': {'line': row, 'character': word.end()}}


        def publish(uri, version):
            text = docs.get(uri, '')
            found = []
            unused = '$unused' if uri.endswith('.php') else 'unused'
            pattern = r'(?<![\w$])' + re.escape(unused) + r'\b'
            if len(re.findall(pattern, text)) == 1:
                for place in spans(text, pattern):
                    found.append({'range': place, 'severity': 4, 'tags': [1],
                                  'message': "Symbol '%s' is declared but not used." % unused})
            for place in spans(text, r'\bgetcwdu\b'):
                found.append({'range': place, 'severity': 2, 'tags': [2], 'message': "'getcwdu' is deprecated."})
                found.append({'range': place, 'severity': 3, 'tags': [2], 'message': 'Use os.getcwd() instead.'})
            for place in spans(text, r'\boldLock\b'):
                found.append({'range': place, 'severity': 4, 'tags': [2], 'message': "'oldLock' is deprecated."})
            for row, line in enumerate(text.split('\n')):
                declared = re.search(r'private const (\w+) = [^;]*;', line)
                if declared:
                    place = {'start': {'line': row, 'character': declared.start()},
                             'end': {'line': row, 'character': declared.end()}}
                    found.append({'range': place, 'severity': 4, 'tags': [1],
                                  'message': "Symbol '%s' is declared but not used." % declared.group(1)})
            for place in list(spans(text, r'\bname\b'))[:1]:
                found.append({'range': place, 'severity': 4, 'message': 'A hint without a tag.'})
            send({'method': 'textDocument/publishDiagnostics',
                  'params': {'uri': uri, 'version': version, 'diagnostics': found}})


        def symbols(text):
            rows = text.split('\n')
            found = []
            for row, line in enumerate(rows):
                declared = re.match(r'\s*class (\w+)', line)
                if declared:
                    found.append({'name': declared.group(1), 'kind': 5, 'row': row, 'at': declared.start(1),
                                  'children': []})
                    continue
                declared = re.match(r'\s*(?:(?:public|protected|private|static) )*(?:const|function) (\w+)', line)
                if declared and found:
                    word = declared.group(1)
                    kind = 14 if 'const ' in line else 9 if word == '__construct' else 6
                    found[-1]['children'].append({'name': word, 'kind': kind, 'row': row, 'at': declared.start(1)})

            def place(item):
                at = {'line': item['row'], 'character': item['at']}
                end = {'line': item['row'], 'character': item['at'] + len(item['name'])}
                return {'name': item['name'], 'kind': item['kind'], 'range': {'start': at, 'end': end},
                        'selectionRange': {'start': at, 'end': end},
                        'children': [place(child) for child in item.get('children', [])]}
            return [place(item) for item in found]


        def references(text, position):
            rows = text.split('\n')
            line = rows[position['line']]
            word = re.match(r'\w+', line[position['character']:])
            if not word:
                return []
            name = word.group()
            return [place for place in spans(text, r'\b' + re.escape(name) + r'\b')
                    if place['start'] != position]


        def stem(uri):
            return os.path.splitext(uri.rsplit('/', 1)[1])[0]


        def rename_edit(move):
            if 'slow' in move['newUri']:
                time.sleep(3)
            folder = move['oldUri'].rsplit('/', 1)[0]
            changes = {}
            for name in sorted(os.listdir(unquote(urlparse(folder).path))):
                uri = folder + '/' + name
                if uri == move['oldUri'] or not name.endswith('.ts'):
                    continue
                if uri in docs:
                    text = docs[uri]
                else:
                    with open(unquote(urlparse(uri).path), encoding='utf-8') as source:
                        text = source.read()
                places = spans(text, r'\./' + re.escape(stem(move['oldUri'])) + r'\b')
                edits = [{'range': place, 'newText': './' + stem(move['newUri'])} for place in places]
                if edits:
                    changes[uri] = edits
            return {'changes': changes}


        \#(pythonLoopHead)
            if method == 'initialize':
                capabilities = {
                    'textDocumentSync': {'openClose': True, 'change': 1},
                    'definitionProvider': True,
                    'semanticTokensProvider': {'full': True, 'legend': {
                        'tokenTypes': ['class'], 'tokenModifiers': ['defaultLibrary']}},
                }
                if sys.argv[0].endswith('intelephense'):
                    capabilities['documentSymbolProvider'] = True
                    capabilities['referencesProvider'] = True
                if sys.argv[0].endswith('typescript-language-server'):
                    capabilities['workspace'] = {'fileOperations': {'willRename': {'filters': [
                        {'scheme': 'file', 'pattern': {'glob': '**/*.{ts,js}', 'matches': 'file'}},
                        {'scheme': 'file', 'pattern': {'glob': '**', 'matches': 'folder'}},
                    ]}}}
                send({'id': ident, 'result': {'capabilities': capabilities}})
            elif method == 'textDocument/didOpen':
                docs[params['textDocument']['uri']] = params['textDocument']['text']
                publish(params['textDocument']['uri'], params['textDocument']['version'])
            elif method == 'textDocument/didChange':
                docs[params['textDocument']['uri']] = params['contentChanges'][-1]['text']
                publish(params['textDocument']['uri'], params['textDocument']['version'])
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
            elif method == 'textDocument/documentSymbol':
                send({'id': ident, 'result': symbols(docs.get(params['textDocument']['uri'], ''))})
            elif method == 'textDocument/references':
                text = docs.get(params['textDocument']['uri'], '')
                found = references(text, params['position'])
                send({'id': ident, 'result': [{'uri': params['textDocument']['uri'], 'range': place}
                                              for place in found]})
            elif method == 'workspace/willRenameFiles':
                send({'id': ident, 'result': rename_edit(params['files'][0])})
            elif method == 'textDocument/definition':
                place = {'start': {'line': 1, 'character': 4}, 'end': {'line': 1, 'character': 9}}
                send({'id': ident, 'result': [{'uri': params['textDocument']['uri'], 'range': place}]})
        \#(pythonLoopTail)
        """#
}

extension UIProbe {
    /// The colour the editor draws over its syntax colours at a text offset, as faded unused code; `nil`
    /// for none.
    func renderedColor(at offset: Int, in editor: NSTextView) -> NSColor? {
        guard let layout = editor.textLayoutManager, let content = layout.textContentManager,
            let location = content.location(content.documentRange.location, offsetBy: offset)
        else { return nil }
        var color: NSColor?
        layout.enumerateRenderingAttributes(from: location, reverse: false) { _, attributes, range in
            if range.contains(location) { color = attributes[.foregroundColor] as? NSColor }
            return false
        }
        return color
    }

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
#endif
