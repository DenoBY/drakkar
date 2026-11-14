#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The picture viewer of Files: an image opens as a picture at 100% with the status bar saying its pixels,
/// type and size in place of Ln, Col, the language, the format and Saved; − and + of the zoom group and ⌘=,
/// ⌘− and ⌘0 with the keyboard in the picture change the zoom; an SVG opens fitted in Preview, ⌘F there
/// moves to Split and finds in the code, and the picture follows the code as it is typed, words in its
/// place while the XML is broken; a PDF says its page; a broken image says it cannot be shown; Markdown
/// still goes Editor → Split → Preview → Editor on ⌥⌘P.
enum FilesImageViewerScenario {
    static let image = "assets/logo.png"
    static let imageWidth = 300
    static let imageHeight = 200
    static let svg = "assets/badge.svg"
    /// `width="56"` comes first: ⌘F finds that 56 before the others.
    static let svgText = """
        <svg width="56" height="40" viewBox="0 0 56 40" xmlns="http://www.w3.org/2000/svg">
          <rect width="56" height="40" rx="6" fill="#3B82F6"/>
          <circle cx="28" cy="20" r="10" fill="#FFFFFF"/>
        </svg>

        """
    static let pdf = "docs/guide.pdf"
    static let pdfPages = 3
    static let broken = "assets/broken.png"
    /// Not a PNG, and over a kilobyte, so the bar says kB.
    static let brokenBytes = Data(String(repeating: "not a png ", count: 205).utf8)
    static let readme = "README.md"
    static let readmeText = "# Shop\n\nThe **shop** sells things.\n"

    static let scenario = Scenario(
        block: .files,
        covers: ScenarioPaths(
            "Sources/DrakkarCore/Files/UnreadableText+Sentence.swift",
            "Sources/DrakkarUI/Files/PictureViewer.swift",
            "Sources/DrakkarUI/Files/ZoomControl.swift",
            "Sources/DrakkarUI/Files/PictureZoom.swift",
            "Sources/DrakkarUI/Files/DecodedPicture.swift",
            "Sources/DrakkarUI/Files/EditorPane+Markdown.swift",
            "Sources/DrakkarUI/Files/MarkdownModeSwitch.swift",
            "Sources/DrakkarUI/Files/FilesStatusBar.swift",
            "Sources/DrakkarUI/Files/FilesStatusFit.swift",
            "Sources/DrakkarUI/Files/FilesWorkArea.swift",
            "Sources/DrakkarUI/Files/FilesMetrics.swift",
            "Sources/DrakkarState/Files/EditorDocument.swift",
            "Sources/DrakkarState/Files/FilesStore+Documents.swift",
            "Sources/DrakkarState/Files/FilesStore+Markdown.swift",
            "Sources/DrakkarCore/Files/PictureKind.swift",
            "Sources/DrakkarModel/Files/UnreadableText.swift",
        ),
        summary:
            "Files viewer: a PNG at 100% with its size in the bar, zoom by buttons and ⌘= ⌘− ⌘0; an SVG in "
            + "Preview, ⌘F to Split, redrawn as typed; a PDF's page; a broken image; Markdown's ⌥⌘P"
    ) { s in
        let pngBytes = try png(width: imageWidth, height: imageHeight)
        let pdfBytes = try pdfDocument(pages: pdfPages)
        let repo = try await s.prepare(
            "Make shop with \(image), \(svg), \(pdf) of \(pdfPages) pages, \(broken) and \(readme)"
        ) {
            let repo = try await s.disk.makeGitRepository("shop")
            for (path, data) in [(image, pngBytes), (pdf, pdfBytes), (broken, brokenBytes)] {
                let file = repo.appending(path: path)
                try FileManager.default.createDirectory(
                    at: file.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try data.write(to: file)
            }
            try await s.disk.commit("Add the shop", writing: [svg: svgText, readme: readmeText], in: repo)
            return repo
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        let mode = try s.ui.files(of: project)

        try await s.step("Press ⇧⌘E (Files)") {
            try s.user.press("e", [.command, .shift], in: window)
        } expect: {
            _ = try s.ui.treeRow("assets/", in: window)
        }

        try await s.step("Click assets/ in the tree") {
            try s.user.press(try s.ui.treeRow("assets/", in: window))
        } expect: {
            _ = try s.ui.treeRow(image, in: window)
        }

        try await raster(window: window, mode: mode, bytes: pngBytes.count, s: s)
        try await vector(window: window, mode: mode, s: s)
        try await pages(window: window, mode: mode, repo: repo, bytes: pdfBytes.count, s: s)

        let brokenMessage = UnviewablePicture.notImage.sentence(name: "broken.png")
        try await open(broken, in: window, s: s) {
            _ = try s.ui.label(brokenMessage, in: window)
            let active = try s.found(mode.active, "a file open")
            try ScenarioCheckFailure.requireEqual(active.path, broken, "the open file")
            let info = "PNG · \(UnreadableText.size(brokenBytes.count))"
            try s.check(info.hasSuffix(" kB"), "the size in kB", got: info)
            try requireStatus(info, in: window, s: s)
            try s.check(zoomGroup(in: window, s: s) == nil, "no zoom group without a picture", got: "one shown")
        }
        await s.shot("broken", of: window)

        try await markdown(window: window, mode: mode, s: s)
    }

    // MARK: - Steps

    /// The PNG: at 100%, its facts in the bar, − and + and the keys with the keyboard in the picture.
    private static func raster(window: NSWindow, mode: FilesStore, bytes: Int, s: ScenarioContext) async throws {
        let info = "\(imageWidth) × \(imageHeight) · PNG · \(UnreadableText.size(bytes))"
        try await open(image, in: window, s: s) {
            let active = try s.found(mode.active, "a file open")
            try ScenarioCheckFailure.requireEqual(active.path, image, "the open file")
            try s.check(active.content == .picture, "shown as a picture", got: "\(active.content)")
            try s.check(info.hasSuffix(" kB"), "the size in kB", got: info)
            try requireStatus(info, in: window, s: s)
            // Smaller than the view, the image shows at 100%.
            try requireZoom("100%", lit: "Actual size", in: window, s: s)
            try s.check(viewerHasKeyboard(window), "the keyboard in the picture", got: s.ui.focus(in: window))
        }
        await s.shot("png", of: window)

        try await s.step("Click + (Zoom in)") {
            try s.user.press(try zoomSegment("Zoom in", in: window, s: s))
        } expect: {
            try requireZoom("125%", lit: nil, in: window, s: s)
        }

        try await s.step("Click − (Zoom out)") {
            try s.user.press(try zoomSegment("Zoom out", in: window, s: s))
        } expect: {
            try requireZoom("100%", lit: "Actual size", in: window, s: s)
            try s.check(viewerHasKeyboard(window), "the keyboard in the picture", got: s.ui.focus(in: window))
        }

        try await s.step("Press ⌘= with the keyboard in the picture") {
            try pressInViewer("=", in: window, s: s)
        } expect: {
            try requireZoom("125%", lit: nil, in: window, s: s)
        }

        try await s.step("Press ⌘− twice") {
            try pressInViewer("-", in: window, s: s)
            try pressInViewer("-", in: window, s: s)
        } expect: {
            try requireZoom("75%", lit: nil, in: window, s: s)
        }

        try await s.step("Press ⌘0 (Fit)") {
            try pressInViewer("0", in: window, s: s)
        } expect: {
            let percent = try zoomPercent(in: window, s: s)
            // The picture is smaller than the view: fitted, it is larger than 100%.
            let value = Int(percent.dropLast()) ?? 0
            try s.check(value > 100, "fitted above 100%", got: percent)
            try requireZoom(percent, lit: "Fit", in: window, s: s)
        }
    }

    /// The SVG: fitted in Preview, no larger than 400%, ⌘F moves to Split, the picture follows the typed code.
    private static func vector(window: NSWindow, mode: FilesStore, s: ScenarioContext) async throws {
        let bytes = UnreadableText.size(svgText.utf8.count)
        try await open(svg, in: window, s: s) {
            let active = try s.found(mode.active, "a file open")
            try ScenarioCheckFailure.requireEqual(active.path, svg, "the open file")
            try ScenarioCheckFailure.requireEqual(mode.markdownMode(of: active), .preview, "the SVG's mode")
            try requireStatus("56 × 40 · SVG · \(bytes)", in: window, s: s)
            try s.check(statusTexts(in: window, s: s).contains("Saved"), "Saved in the bar", got: "none")
            // 56 × 40 would fit far larger: a fitted SVG stops at 400%.
            try requireZoom("400%", lit: "Fit", in: window, s: s)
        }
        await s.shot("svg-preview", of: window)

        try await s.step("Press ⌘F in Preview") {
            try s.user.press("f", .command, in: window)
        } expect: {
            let active = try s.found(mode.active, "a file open")
            try ScenarioCheckFailure.requireEqual(mode.markdownMode(of: active), .split, "the SVG's mode")
            _ = try s.found(s.ui.views(in: window).first { $0 is FindBar }, "the find bar")
            _ = try s.ui.editorText(in: window)
            try s.check(zoomGroup(in: window, s: s) != nil, "the picture's zoom group beside the code", got: "none")
        }

        try await s.step("Type 56 into the find bar") {
            s.user.type("56", in: window)
        } expect: {
            // width="56", the viewBox's 56 and the rect's width="56", the first one current.
            let bar = try s.found(s.ui.views(in: window).first { $0 is FindBar }, "the find bar")
            _ = try s.ui.label(SearchCounter.position(0, of: 3), in: window, inside: bar)
        }

        try await s.step("Click × (Close find)") {
            let bar = try s.found(s.ui.views(in: window).first { $0 is FindBar }, "the find bar")
            let close = UIProbe.subtree(bar).compactMap { $0 as? ChromeButton }
                .first { $0.toolTip == "Close find (Esc)" }
            try s.user.press(try s.found(close, "the find bar's ×"))
        } expect: {
            let editor = try s.ui.editorText(in: window)
            try s.check(window.firstResponder === editor, "the code focused", got: s.ui.focus(in: window))
            let first = (editor.string as NSString).range(of: "56")
            try ScenarioCheckFailure.requireEqual(editor.selectedRange(), first, "the first 56 selected")
        }

        try await s.step("Type 156 over the selected 56") {
            s.user.type("156", in: window)
        } expect: {
            let active = try s.found(mode.active, "a file open")
            try s.check(active.buffer.contains("width=\"156\""), "width=\"156\" in the code", got: active.buffer)
            try ScenarioCheckFailure.requireEqual(
                active.viewerFacts,
                .size(width: 156, height: 40),
                "the picture redrawn from the typed code"
            )
        }
        await s.shot("svg-split", of: window)

        let notValid = UnviewablePicture.notSVG(detail: nil).sentence(name: "badge.svg")
        try await s.step("Type < into the width") {
            s.user.type("<", in: window)
        } expect: {
            _ = try s.ui.label(notValid, in: window)
        }

        try await s.step("Press Delete") {
            s.user.type("\u{7f}", in: window)
        } expect: {
            let active = try s.found(mode.active, "a file open")
            try ScenarioCheckFailure.requireEqual(
                active.viewerFacts,
                .size(width: 156, height: 40),
                "the picture back"
            )
            try s.check(s.ui.labels(notValid, in: window).isEmpty, "the words gone", got: "still shown")
        }
    }

    /// The PDF: fitted to its width, page 1 of 3 in the bar.
    private static func pages(
        window: NSWindow,
        mode: FilesStore,
        repo: URL,
        bytes: Int,
        s: ScenarioContext
    ) async throws {
        try await s.step("Click docs/ in the tree") {
            try s.user.press(try s.ui.treeRow("docs/", in: window))
        } expect: {
            _ = try s.ui.treeRow(pdf, in: window)
        }
        try await open(pdf, in: window, s: s) {
            let active = try s.found(mode.active, "a file open")
            try ScenarioCheckFailure.requireEqual(active.path, pdf, "the open file")
            try s.check(active.content == .picture, "shown as pages", got: "\(active.content)")
            try requireStatus("Page 1 of \(pdfPages) · \(UnreadableText.size(bytes))", in: window, s: s)
            let percent = try zoomPercent(in: window, s: s)
            try requireZoom(percent, lit: "Fit width", in: window, s: s)
        }
        await s.shot("pdf", of: window)
    }

    /// README.md: Editor → Split → Preview → Editor on ⌥⌘P, as before SVG shared the switch.
    private static func markdown(window: NSWindow, mode: FilesStore, s: ScenarioContext) async throws {
        try await open(readme, in: window, s: s) {
            let active = try s.found(mode.active, "a file open")
            try ScenarioCheckFailure.requireEqual(active.path, readme, "the open file")
            try ScenarioCheckFailure.requireEqual(mode.markdownMode(of: active), .editor, "README's mode")
            let editor = try s.ui.editorText(in: window)
            try s.check(window.firstResponder === editor, "the code focused", got: s.ui.focus(in: window))
        }
        for (next, preview) in [(MarkdownViewMode.split, true), (.preview, true), (.editor, false)] {
            try await s.step("Press ⌥⌘P for \(next)") {
                try s.user.press("p", [.command, .option], in: window)
            } expect: {
                let active = try s.found(mode.active, "a file open")
                try ScenarioCheckFailure.requireEqual(mode.markdownMode(of: active), next, "README's mode")
                let shown = s.ui.views(in: window).contains {
                    String(describing: type(of: $0)) == "MarkdownPreviewView"
                }
                try s.check(shown == preview, "the rendered page shown: \(preview)", got: "\(shown)")
            }
        }
    }

    /// Clicks the row of the file at `path` in the tree and presses Return, as the keyboard goes into the tab.
    private static func open(
        _ path: String,
        in window: NSWindow,
        s: ScenarioContext,
        expect: () async throws -> Void
    ) async throws {
        try await s.step("Click \(path) in the tree") {
            try s.user.press(try s.ui.treeRow(path, in: window))
        } expect: {
            _ = try s.ui.treeRow(path, in: window)
        }
        try await s.step("Press Return to go into \(path)", { s.user.type("\n", in: window) }, expect: expect)
    }

    // MARK: - Probes

    private static let missingZoom = ScenarioCheckFailure(expected: "the zoom group on screen", actual: "none")

    /// The texts of the Files status bar on screen, left to right as laid out.
    static func statusTexts(in window: NSWindow, s: ScenarioContext) -> [String] {
        s.ui.views(in: window).compactMap { $0 as? FilesStatusBar }.flatMap(UIProbe.subtree)
            .filter(UIProbe.isOnScreen).compactMap { ($0 as? NSTextField)?.stringValue }.filter { !$0.isEmpty }
    }

    /// Fails unless the bar shows `info` and none of a text's caret, language, format or save state.
    ///
    /// An SVG in Preview keeps its save state: the bar of its code is the bar of a text.
    static func requireStatus(_ info: String, in window: NSWindow, s: ScenarioContext) throws(ScenarioCheckFailure) {
        let texts = statusTexts(in: window, s: s)
        try s.check(texts.contains(info), "“\(info)” in the status bar", got: texts.joined(separator: " | "))
        let textOnly = texts.filter { text in
            text.hasPrefix("Ln ") || ["Plain text", "UTF-8", "LF"].contains { text.contains($0) }
        }
        try s.check(textOnly.isEmpty, "no caret, language or format", got: textOnly.joined(separator: " | "))
        if !info.contains("SVG") {
            try s.check(!texts.contains("Saved"), "no Saved for a file shown only", got: texts.joined(separator: " | "))
        }
    }

    /// The zoom group on screen; an SVG in Split has only its picture's.
    static func zoomGroup(in window: NSWindow, s: ScenarioContext) -> NSView? {
        s.ui.views(in: window).first { $0.accessibilityRole() == .group && $0.accessibilityLabel() == "Zoom" }
    }

    static func zoomSegment(_ label: String, in window: NSWindow, s: ScenarioContext) throws(ScenarioCheckFailure)
        -> NSView
    {
        guard let group = zoomGroup(in: window, s: s) else { throw missingZoom }
        let segment = UIProbe.subtree(group).first { $0.accessibilityLabel() == label }
        return try s.found(segment, "“\(label)” in the zoom group")
    }

    /// The percent the zoom group shows, as `125%`.
    static func zoomPercent(in window: NSWindow, s: ScenarioContext) throws(ScenarioCheckFailure) -> String {
        guard let group = zoomGroup(in: window, s: s) else { throw missingZoom }
        let percent = UIProbe.subtree(group).compactMap { ($0 as? NSTextField)?.stringValue }
            .first { $0.hasSuffix("%") }
        return try s.found(percent, "the percent in the zoom group")
    }

    /// Fails unless the group shows `percent` and lights only `lit` of Fit and 1:1.
    static func requireZoom(
        _ percent: String,
        lit: String?,
        in window: NSWindow,
        s: ScenarioContext
    ) throws(ScenarioCheckFailure) {
        try ScenarioCheckFailure.requireEqual(try zoomPercent(in: window, s: s), percent, "the zoom")
        for name in ["Fit", "Fit width", "Actual size"] {
            guard let group = zoomGroup(in: window, s: s),
                let segment = UIProbe.subtree(group).first(where: { $0.accessibilityLabel() == name })
            else { continue }
            let isLit = segment.accessibilityValue() as? Bool ?? false
            try s.check(isLit == (name == lit), "\(name) lit: \(name == lit)", got: "\(isLit)")
        }
    }

    /// Presses ⌘ with `key` while the viewer has the keyboard, as the keyboard does in a key window.
    ///
    /// Files hands a window's ⌘-keys down to its tabs only while the window is key, and the scenario's
    /// window is not while the app is not active: the press then goes to the viewer as Files would hand
    /// it over.
    static func pressInViewer(_ key: String, in window: NSWindow, s: ScenarioContext) throws(ScenarioCheckFailure) {
        if window.isKeyWindow {
            try s.user.press(key, .command, in: window)
            return
        }
        let responder = window.firstResponder as? NSView
        let viewer = responder.flatMap { view in
            sequence(first: view, next: \.superview).first { String(describing: type(of: $0)) == "PictureViewer" }
        }
        let codes: [String: UInt16] = ["=": 24, "-": 27, "0": 29]
        guard let viewer,
            let event = NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: .command,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                characters: key,
                charactersIgnoringModifiers: key,
                isARepeat: false,
                keyCode: codes[key] ?? 0
            )
        else { throw ScenarioCheckFailure(expected: "the keyboard in the picture", actual: s.ui.focus(in: window)) }
        try s.check(viewer.performKeyEquivalent(with: event), "⌘\(key) taken by the viewer", got: "not taken")
    }

    /// True while the keyboard is in the picture viewer.
    static func viewerHasKeyboard(_ window: NSWindow) -> Bool {
        guard let view = window.firstResponder as? NSView else { return false }
        return sequence(first: view, next: \.superview).contains {
            String(describing: type(of: $0)) == "PictureViewer"
        }
    }

    // MARK: - Files

    /// A PNG of noise, so it weighs kilobytes.
    static func png(width: Int, height: Int) throws -> Data {
        var generator = SystemRandomNumberGenerator()
        let pixels = (0..<width * height * 4).map { index in
            index % 4 == 3 ? 255 : UInt8.random(in: 0...255, using: &generator)
        }
        let data = NSMutableData()
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let provider = CGDataProvider(data: Data(pixels) as CFData),
            let image = CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: width * 4,
                space: space,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
            ),
            let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { throw ScenarioCheckFailure(expected: "a PNG made", actual: "none") }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw ScenarioCheckFailure(expected: "a PNG written", actual: "none")
        }
        return data as Data
    }

    /// A US Letter PDF of `pages` pages, a bar lower on each.
    static func pdfDocument(pages: Int) throws -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
            let context = CGContext(consumer: consumer, mediaBox: &box, nil)
        else { throw ScenarioCheckFailure(expected: "a PDF made", actual: "none") }
        for page in 1...pages {
            context.beginPDFPage(nil)
            context.setFillColor(CGColor(srgbRed: 0.23, green: 0.51, blue: 0.96, alpha: 1))
            context.fill(CGRect(x: 72, y: 792 - 72 - 60 * CGFloat(page), width: 320, height: 36))
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }
}
#endif
