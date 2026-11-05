import AppKit
import DrakkarCore
import DrakkarState
import SwiftUI
import Testing

@testable import DrakkarUI

/// The real editor in a window, with what a test needs of its views.
@MainActor
final class FlowCodeEditorRig {
    /// Headings and paragraphs of two to three rows each, every source line its own block or a blank between them.
    static let longText: String = (0..<120).map { index in
        index % 2 == 0
            ? "## Section \(index)"
            : String(repeating: "Words that wrap around in the narrow editor of the window. ", count: 3)
    }.joined(separator: "\n\n")

    let window: NSWindow
    let host: NSView
    let editor: FlowCodeView
    let scroll: ChromeScrollView
    let text: CodeTextView
    private(set) var saved: [String] = []
    private(set) var reverts = 0

    init(
        text content: String = FlowCodeEditorRig.longText,
        preview: FlowCodePreview?,
        isEditable: Bool = true,
        revertsTo revertText: String? = nil
    ) throws {
        var saveBox: ((String) -> Void)?
        var revertBox: (() -> Void)?
        host = NSHostingView(
            rootView: FlowCodeEditor(
                text: content,
                language: SyntaxLanguage.forPath("PROMPT.md"),
                isEditable: isEditable,
                placeholder: "",
                preview: preview,
                save: { saveBox?($0) },
                revert: revertText.map { value in
                    {
                        revertBox?()
                        return value
                    }
                }
            )
        )
        window = Bench.window(with: host, size: NSSize(width: 620, height: 400))
        Bench.settle(window)
        editor = try #require(Self.find(FlowCodeView.self, in: host))
        scroll = try #require(Self.find(ChromeScrollView.self, in: editor))
        self.text = try #require(scroll.documentView as? CodeTextView)
        saveBox = { [weak self] in self?.saved.append($0) }
        revertBox = { [weak self] in self?.reverts += 1 }
        settle()
    }

    static func find<View: NSView>(_ type: View.Type, in view: NSView) -> View? {
        for child in view.subviews {
            if let found = (child as? View) ?? find(type, in: child) { return found }
        }
        return nil
    }

    var modeSwitch: MarkdownModeSwitch? { Self.find(MarkdownModeSwitch.self, in: host) }
    var page: MarkdownPreviewView? { Self.find(MarkdownPreviewView.self, in: host) }

    func settle() {
        Bench.settle(window)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
        Bench.settle(window)
    }

    /// Picks a mode on the switch, as a click on its segment does.
    func pick(_ mode: MarkdownViewMode) throws {
        let control = try #require(modeSwitch)
        control.onPick?(mode)
        settle()
    }

    /// The zero-based source line of the top row.
    var topLogicalLine: Int {
        get throws {
            let offset = try #require(text.rowStart(at: scroll.contentView.bounds.minY))
            return (text.string as NSString).substring(to: offset).count { $0 == "\n" }
        }
    }

    /// Scrolls so that the zero-based source line `line` is at the top.
    func scrollCode(toLine line: Int) {
        editor.scrollCode(toLine: Double(line + 1))
        settle()
    }

    /// True when the first columns stand clear of the gutter, as the clip view's origin says.
    var startsLeftOfGutter: Bool {
        let clip = scroll.contentView
        return clip.bounds.minX == -clip.contentInsets.left
    }

    /// Waits for the page and its fonts, which move the text as they arrive.
    func pageReady() async throws -> MarkdownPreviewView {
        let page = try #require(page)
        #expect(await eventually { page.isLoaded })
        #expect(await page.evaluate("await document.fonts.ready; return true", [:]) as? Bool == true)
        return page
    }

    /// The text on the page.
    func pageText() async throws -> String {
        let page = try #require(page)
        return await page.evaluate("return document.getElementById('md-root').innerText", [:]) as? String ?? ""
    }

    /// The HTML of the page's text.
    func pageHTML() async throws -> String {
        let page = try #require(page)
        return await page.evaluate("return document.getElementById('md-root').innerHTML", [:]) as? String ?? ""
    }

    func eventually(_ condition: () async -> Bool) async -> Bool {
        for _ in 0..<500 {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return await condition()
    }
}

@MainActor
@Suite("The Settings file editor shows its Markdown as the Files editor does")
struct FlowCodeEditorPreviewTests {
    private func description(
        modes: SettingsEditorModes = SettingsEditorModes(),
        key: String? = "file",
        defaultMode: MarkdownViewMode = .editor,
        ignoresPickedMode: Bool = false
    ) -> FlowCodePreview {
        FlowCodePreview(modes: modes, key: key, defaultMode: defaultMode, ignoresPickedMode: ignoresPickedMode)
    }

    @Test("Without a description there is no switch and no page; with one the switch stands at the top right")
    func switchOnlyWithDescription() throws {
        let plain = try FlowCodeEditorRig(preview: nil)
        defer { plain.window.close() }
        #expect(plain.modeSwitch == nil)
        #expect(plain.page == nil)
        #expect(plain.scroll.frame == plain.editor.bounds)

        let rig = try FlowCodeEditorRig(preview: description())
        defer { rig.window.close() }
        let control = try #require(rig.modeSwitch)
        #expect(rig.page == nil)
        #expect(rig.scroll.frame == rig.editor.bounds)
        #expect(control.mode == .editor)
        #expect(control.frame.maxY == rig.editor.bounds.height - FilesMetrics.markdownSwitchTop)
        #expect(control.frame.maxX < rig.editor.bounds.width - ScrollerMetrics.strip)
    }

    @Test("A file opens in its default mode, then in the mode picked for its key; no key keeps none")
    func defaultModeAndMemory() throws {
        let modes = SettingsEditorModes()
        let first = try FlowCodeEditorRig(preview: description(modes: modes))
        #expect(first.modeSwitch?.mode == .editor)
        try first.pick(.preview)
        #expect(first.scroll.isHidden)
        first.window.close()

        let again = try FlowCodeEditorRig(preview: description(modes: modes))
        defer { again.window.close() }
        #expect(again.modeSwitch?.mode == .preview)
        #expect(again.scroll.isHidden)
        #expect(again.page?.isHidden == false)

        let other = try FlowCodeEditorRig(preview: description(modes: modes, key: "other"))
        defer { other.window.close() }
        #expect(other.modeSwitch?.mode == .editor)

        let opensInPreview = try FlowCodeEditorRig(preview: description(modes: modes, key: "new", defaultMode: .preview))
        defer { opensInPreview.window.close() }
        #expect(opensInPreview.modeSwitch?.mode == .preview)

        let ignoring = try FlowCodeEditorRig(preview: description(modes: modes, ignoresPickedMode: true))
        defer { ignoring.window.close() }
        #expect(ignoring.modeSwitch?.mode == .editor)

        let keyless = try FlowCodeEditorRig(preview: description(modes: modes, key: nil))
        try keyless.pick(.split)
        keyless.window.close()
        #expect(modes.mode(of: nil) == nil)
        let keylessAgain = try FlowCodeEditorRig(preview: description(modes: modes, key: nil))
        defer { keylessAgain.window.close() }
        #expect(keylessAgain.modeSwitch?.mode == .editor)
    }

    @Test("Going through the modes loses no edit, and the page shows what is not saved yet")
    func modesKeepTheEdit() async throws {
        let rig = try FlowCodeEditorRig(text: "# Title\n", preview: description())
        defer { rig.window.close() }
        let end = (rig.text.string as NSString).length
        rig.text.insertText("Typed word.\n", replacementRange: NSRange(location: end, length: 0))
        let typed = rig.text.string
        try rig.pick(.split)
        #expect(await rig.eventually { (try? await rig.pageText())?.contains("Typed word.") == true })
        try rig.pick(.preview)
        try rig.pick(.editor)
        #expect(rig.text.string == typed)
        #expect(rig.saved.isEmpty)

        try rig.pick(.split)
        let more = (rig.text.string as NSString).length
        rig.text.insertText("Later word.", replacementRange: NSRange(location: more, length: 0))
        #expect(await rig.eventually { (try? await rig.pageText())?.contains("Later word.") == true })
    }

    @Test("Split gives the code and the page their sides, with the divider between them")
    func splitLayout() async throws {
        let rig = try FlowCodeEditorRig(preview: description())
        defer { rig.window.close() }
        try rig.pick(.split)
        let page = try #require(rig.page)
        let width = rig.editor.bounds.width
        #expect(rig.scroll.frame.width == (width * 0.5).rounded())
        #expect(page.frame.minX == rig.scroll.frame.maxX + 1)
        #expect(page.frame.maxX == width)
        #expect(!rig.scroll.isHidden)
        #expect(!page.isHidden)
        #expect(rig.startsLeftOfGutter)
    }

    @Test("Preview and back to Editor stand at the same source line, its first columns clear of the gutter")
    func backFromPreview() async throws {
        let rig = try FlowCodeEditorRig(preview: description())
        defer { rig.window.close() }
        rig.scrollCode(toLine: 80)
        #expect(try rig.topLogicalLine == 80)
        let top = rig.scroll.contentView.bounds.minY
        try rig.pick(.preview)
        // Before the page is there, the line asked of it comes back as it was.
        try rig.pick(.editor)
        #expect(await rig.eventually { rig.scroll.contentView.bounds.minY == top })
        try rig.pick(.preview)
        let page = try await rig.pageReady()
        page.scroll(toLine: 81)
        #expect(await rig.eventually { abs((await page.topLine() ?? 0) - 81) < 0.5 })
        rig.scrollCode(toLine: 20)
        try rig.pick(.editor)
        #expect(await rig.eventually { abs(rig.editor.codeTopLine - 81) < 0.5 })
        #expect(rig.startsLeftOfGutter)
        #expect(!rig.scroll.isHidden)
        #expect(rig.text.frame.height > rig.scroll.contentView.bounds.height)
    }

    @Test("A file first shown in Preview has its code in place at the first look")
    func firstLookFromPreview() async throws {
        let rig = try FlowCodeEditorRig(preview: description(defaultMode: .preview))
        defer { rig.window.close() }
        #expect(rig.scroll.isHidden)
        _ = try await rig.pageReady()
        try rig.pick(.editor)
        rig.settle()
        #expect(!rig.scroll.isHidden)
        #expect(rig.startsLeftOfGutter)
        #expect(rig.scroll.contentView.bounds.minY == 0)
        #expect(rig.text.frame.width == rig.scroll.contentSize.width - rig.scroll.contentView.contentInsets.left)
    }

    @Test("In Split the page and the code follow each other by source lines")
    func splitFollows() async throws {
        let rig = try FlowCodeEditorRig(preview: description())
        defer { rig.window.close() }
        try rig.pick(.split)
        let page = try await rig.pageReady()
        rig.scrollCode(toLine: 60)
        #expect(await rig.eventually { abs((await page.topLine() ?? 0) - 61) < 0.5 })
        page.owner?.previewScrolled(toLine: 101)
        rig.settle()
        #expect(try rig.topLogicalLine == 100)
    }

    @Test("In Preview ⌘S saves what was typed; Esc and find do nothing")
    func keysInPreview() async throws {
        let rig = try FlowCodeEditorRig(text: "# Title\n", preview: description(), revertsTo: "reverted")
        defer { rig.window.close() }
        rig.text.insertText("Typed", replacementRange: NSRange(location: 0, length: 0))
        let typed = rig.text.string
        try rig.pick(.preview)
        let page = try #require(rig.page)
        page.owner?.previewCancelled()
        page.owner?.previewWantsFind()
        page.owner?.previewWantsFindNext(backwards: false)
        #expect(rig.text.string == typed)
        #expect(rig.reverts == 0)
        #expect(rig.saved.isEmpty)
        page.saveFile(nil)
        #expect(rig.saved == [typed])
        page.saveFile(nil)
        #expect(rig.saved == [typed])
    }

    @Test("A read-only editor switches modes and saves nothing")
    func readOnlySavesNothing() throws {
        let rig = try FlowCodeEditorRig(preview: description(defaultMode: .preview), isEditable: false)
        defer { rig.window.close() }
        try #require(rig.page).saveFile(nil)
        #expect(rig.saved.isEmpty)
        try rig.pick(.editor)
        #expect(!rig.text.isEditable)
    }
}

@MainActor
@Suite("The links and the shortcut of the Settings editor's preview")
struct FlowCodeEditorLinkTests {
    /// What the page's links asked for.
    private final class Opened {
        var files: [String] = []
        var urls: [URL] = []
    }

    private func description(
        location: MarkdownLocation,
        opened: Opened = Opened(),
        read: (@MainActor (String) async -> Data?)? = nil
    ) -> FlowCodePreview {
        FlowCodePreview(
            modes: SettingsEditorModes(),
            location: location,
            read: read,
            openFile: { opened.files.append($0) },
            openURL: { opened.urls.append($0) }
        )
    }

    @Test("A click opens the web in the browser and a listed file in its tab; a file not listed or blocked, nothing")
    func eachLink() throws {
        let opened = Opened()
        let location = MarkdownLocation(path: "docs/guide.md", files: ["docs/guide.md", "docs/a.md"])
        let rig = try FlowCodeEditorRig(
            text: "# Title",
            preview: description(location: location, opened: opened)
        )
        defer { rig.window.close() }
        try rig.pick(.preview)
        let owner = try #require(rig.page?.owner)

        let url = try #require(URL(string: "https://example.com/a"))
        owner.previewOpens(.external(url))
        #expect(opened.urls == [url])

        owner.previewOpens(.file(path: "docs/a.md", anchor: "part"))
        #expect(opened.files == ["docs/a.md"])

        // Its own file scrolls; missing, of another skill or above the root it opens nothing.
        owner.previewOpens(.file(path: "docs/guide.md", anchor: "part"))
        owner.previewOpens(.file(path: "docs/gone.md", anchor: nil))
        owner.previewOpens(.file(path: "../other/SKILL.md", anchor: nil))
        owner.previewOpens(.anchor("part"))
        owner.previewOpens(.fileLine(FileReference(path: "docs/a.md", line: 2)))
        owner.previewOpens(.blocked)
        #expect(opened.files == ["docs/a.md"])
        #expect(opened.urls == [url])
    }

    @Test("Without a list the page keeps relative links as text, and raw HTML's link opens nothing")
    func noList() async throws {
        let opened = Opened()
        let rig = try FlowCodeEditorRig(
            text: "[file](a.md) and [web](https://example.com) and [part](#part)",
            preview: description(location: MarkdownLocation(path: ""), opened: opened)
        )
        defer { rig.window.close() }
        try rig.pick(.preview)
        _ = try await rig.pageReady()
        #expect(await rig.eventually { (try? await rig.pageText())?.contains("file and web") == true })
        let html = try await rig.pageHTML()
        #expect(!html.contains("href=\"a.md\""))
        #expect(html.contains("href=\"https://example.com\""))
        #expect(html.contains("href=\"#part\""))
        try #require(rig.page?.owner).previewOpens(.file(path: "a.md", anchor: nil))
        #expect(opened.files.isEmpty)
    }

    @Test("On the page a listed file is a link; another skill's or a missing file is its text")
    func listedOnPage() async throws {
        let location = MarkdownLocation(path: "SKILL.md", files: ["SKILL.md", "a.md"])
        let rig = try FlowCodeEditorRig(
            text: "[a](a.md) and [other](../other/SKILL.md) and [gone](gone.md)",
            preview: description(location: location)
        )
        defer { rig.window.close() }
        try rig.pick(.preview)
        _ = try await rig.pageReady()
        #expect(await rig.eventually { (try? await rig.pageHTML())?.contains("href=\"a.md\"") == true })
        let html = try await rig.pageHTML()
        #expect(!html.contains("other/SKILL.md"))
        #expect(!html.contains("gone.md"))
    }

    @Test("A read decodes the path of a URL and never leaves the root")
    func reading() async {
        var asked: [String] = []
        let read = FlowCodePreview.reading { path in
            asked.append(path)
            return Data(path.utf8)
        }
        #expect(await read("my%20pic.png") == Data("my pic.png".utf8))
        #expect(await read("docs/./a.png") == Data("docs/a.png".utf8))
        #expect(await read("docs/../a.png") == Data("a.png".utf8))
        #expect(await read("../secret") == nil)
        #expect(await read("docs/../../secret") == nil)
        #expect(await read("%2E%2E/secret") == nil)
        #expect(await read("docs%2F..%2F..%2Fsecret") == nil)
        #expect(await read("") == nil)
        #expect(asked == ["my pic.png", "docs/a.png", "a.png"])
    }

    @Test("The page asks for its picture through the description's read, by the file's own folder")
    func pictureReachesRead() async throws {
        var asked: [String] = []
        let read = FlowCodePreview.reading { path -> Data? in
            asked.append(path)
            return nil
        }
        let rig = try FlowCodeEditorRig(
            text: "![pic](my%20pic.png)",
            preview: description(location: MarkdownLocation(path: "docs/guide.md", files: []), read: read)
        )
        defer { rig.window.close() }
        try rig.pick(.preview)
        _ = try await rig.pageReady()
        #expect(await rig.eventually { asked == ["docs/my pic.png"] })
    }

    private func settingsWindow() throws -> (SettingsWindowController, BenchProject) {
        let bench = try BenchProject(name: "settings-markdown")
        let app = AppStore(services: bench.store.services)
        let model = SettingsModel(
            app: app,
            updates: UpdateChecker(feed: FlowCodeEditorNoReleases(), currentVersion: "0.1.0", app: app),
            languages: LanguageServersStore(scanner: FlowCodeEditorNoServers()),
            settingsPath: "settings.json"
        )
        return (SettingsWindowController(model: model), bench)
    }

    /// Hosts an editor in the window, as the page shows it.
    private func host(_ preview: FlowCodePreview?, in window: NSWindow?) throws -> NSView {
        let content = try #require(window?.contentView)
        let host = NSHostingView(
            rootView: FlowCodeEditor(
                text: "# Title",
                language: nil,
                isEditable: true,
                placeholder: "",
                preview: preview,
                save: { _ in }
            )
        )
        host.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        content.addSubview(host)
        content.layoutSubtreeIfNeeded()
        return host
    }

    @Test("The window takes the shortcut for the shown editor, without its focus; no preview turns the item off")
    func windowTakesTheCommand() throws {
        let (controller, _) = try settingsWindow()
        defer { controller.window?.close() }
        #expect(controller.window?.delegate === controller)
        let action = #selector(MarkdownMenuCommands.cycleMarkdownView(_:))
        #expect(controller.responds(to: action))
        let item = NSMenuItem(title: "Markdown / SVG Preview", action: action, keyEquivalent: "p")
        #expect(!controller.validateMenuItem(item))

        let plain = try host(nil, in: controller.window)
        #expect(!controller.validateMenuItem(item))
        plain.removeFromSuperview()

        let shown = try host(FlowCodePreview(modes: SettingsEditorModes()), in: controller.window)
        let control = try #require(FlowCodeEditorRig.find(MarkdownModeSwitch.self, in: shown))
        #expect(controller.validateMenuItem(item))
        for mode in [MarkdownViewMode.split, .preview, .editor] {
            controller.cycleMarkdownView(nil)
            #expect(control.mode == mode)
        }

        shown.isHidden = true
        #expect(!controller.validateMenuItem(item))
    }

    @Test("With the focus in the editor the shortcut keeps it in the same area")
    func focusStaysInTheArea() async throws {
        let rig = try FlowCodeEditorRig(preview: FlowCodePreview(modes: SettingsEditorModes()))
        defer { rig.window.close() }
        rig.window.makeFirstResponder(rig.text)
        let editor = rig.editor
        editor.markdown?.cycle()
        rig.settle()
        #expect(rig.window.firstResponder === rig.text)
        let page = try await rig.pageReady()
        editor.markdown?.cycle()
        rig.settle()
        #expect(rig.window.firstResponder === page.focusView)
        editor.markdown?.cycle()
        rig.settle()
        #expect(rig.window.firstResponder === rig.text)

        rig.window.makeFirstResponder(nil)
        editor.markdown?.cycle()
        rig.settle()
        #expect(rig.window.firstResponder !== rig.text)
    }

    @Test("The switch's tooltips name the shortcut the description gives")
    func tooltipsNameTheKeys() throws {
        var preview = FlowCodePreview(modes: SettingsEditorModes())
        preview.cycleKeys = Keymap.keys(ofCommand: "markdownPreview", in: ["markdownPreview": "⌃⌘P"])
        let rig = try FlowCodeEditorRig(preview: preview)
        defer { rig.window.close() }
        let control = try #require(rig.modeSwitch)
        #expect(control.cycleKeys == "⌃⌘P")
        #expect(control.subviews.allSatisfy { $0.toolTip?.contains("⌃⌘P") == true })
    }
}

private struct FlowCodeEditorNoReleases: ReleaseFeed {
    func latest() async throws(ReleaseFeedError) -> Release {
        Release(version: "0.1.0", page: URL(filePath: "/"))
    }
}

private struct FlowCodeEditorNoServers: LanguageServerScanning {
    let userConfigPath = "/nowhere/lsp.json"
    func scan() async -> LanguageServerScan { LanguageServerScan(entries: [], found: [:], homeDirectory: "/") }
    func createUserConfigIfMissing() async throws {}
}
