#if DEBUG
import AppKit
import DrakkarCore
import DrakkarHostDarwin
import DrakkarModel
import DrakkarServices
import DrakkarState
import DrakkarTerminal
import DrakkarUI
import Foundation

/// What the app's windows show, read the way a user would look for it: by window, text and title.
///
/// Each lookup throws ``ScenarioCheckFailure`` with what it found instead, so a step's `expect` can
/// simply call it.
struct UIProbe {
    let app: ScenarioApp

    // MARK: - Windows

    /// The open project rooted at `root`.
    func project(at root: URL) throws(ScenarioCheckFailure) -> ProjectStore {
        guard let project = app.store.appWindows.project(at: root) else {
            let open = app.store.appWindows.projects.map(\.project.name)
            throw ScenarioCheckFailure(
                expected: "\(root.lastPathComponent) open as a project",
                actual: open.isEmpty ? "no project open" : "open: \(open.joined(separator: ", "))"
            )
        }
        return project
    }

    /// The visible project window that shows the project rooted at `root`.
    func projectWindow(of root: URL) throws(ScenarioCheckFailure) -> NSWindow {
        let project = try project(at: root)
        // The window of the project's tab, whichever of its places it shows.
        let window = NSApp.windows.first { window in
            window.isVisible && (window.windowController as? ProjectWindowController)?.project?.tabStore === project
        }
        guard let window else {
            let visible = NSApp.windows.filter(\.isVisible).map { $0.title.isEmpty ? "untitled" : $0.title }
            throw ScenarioCheckFailure(
                expected: "a project window showing \(root.lastPathComponent)",
                actual: visible.isEmpty ? "no window on screen" : "windows: \(visible.joined(separator: ", "))"
            )
        }
        return window
    }

    // MARK: - Views

    /// Every view on screen in `window`, overlays and the submenus in its child windows included, those a submenu
    /// opened in turn too.
    func views(in window: NSWindow) -> [NSView] {
        Self.windows(of: window).compactMap(\.contentView).flatMap(Self.subtree).filter(Self.isOnScreen)
    }

    /// `window` and its child windows, theirs too.
    private static func windows(of window: NSWindow) -> [NSWindow] {
        [window] + (window.childWindows ?? []).flatMap(windows(of:))
    }

    /// Text views on screen in `window` that read exactly `text`.
    func labels(_ text: String, in window: NSWindow) -> [NSTextField] {
        views(in: window).compactMap { $0 as? NSTextField }.filter { $0.stringValue == text }
    }

    /// The first text on screen in `window` that reads `text`, searched inside `container` when given.
    func label(_ text: String, in window: NSWindow, inside container: NSView? = nil) throws(ScenarioCheckFailure)
        -> NSTextField
    {
        let found = labels(text, in: window).first { label in container.map { label.isDescendant(of: $0) } ?? true }
        guard let found else {
            throw ScenarioCheckFailure(expected: "“\(text)” on screen", actual: summary(of: window))
        }
        return found
    }

    /// The status `word` on screen in `window`, inside `container` when given: a dot with the word beside it, or a dot
    /// alone with the word in its tooltip, as a calm status shows it.
    ///
    /// - Returns: The view that holds the dot and says the word.
    @discardableResult
    func statusDot(_ word: String, in window: NSWindow, inside container: NSView? = nil) throws(ScenarioCheckFailure)
        -> NSView
    {
        let found = views(in: window).first { view in
            guard container.map({ view.isDescendant(of: $0) }) ?? true, !view.isHiddenOrHasHiddenAncestor,
                UIProbe.subtree(view).contains(where: { $0 is StatusDotView && !$0.isHidden })
            else { return false }
            let shown = UIProbe.subtree(view).contains { ($0 as? NSTextField)?.stringValue == word && !$0.isHidden }
            return view.toolTip == word || (view is StatusWordView && shown)
        }
        guard let found else {
            throw ScenarioCheckFailure(expected: "a status dot saying “\(word)”", actual: summary(of: window))
        }
        return found
    }

    /// The enabled-or-not button on screen in `window` titled `title`, inside `container` when given.
    func button(_ title: String, in window: NSWindow, inside container: NSView? = nil) throws(ScenarioCheckFailure)
        -> ChromeButton
    {
        let found = views(in: window).compactMap { $0 as? ChromeButton }.first { button in
            button.title == title && (container.map { button.isDescendant(of: $0) } ?? true)
        }
        guard let found else {
            throw ScenarioCheckFailure(expected: "a “\(title)” button on screen", actual: summary(of: window))
        }
        return found
    }

    /// The dialog on screen in `window` whose title reads `title`.
    func dialog(_ title: String, in window: NSWindow) -> DialogView? {
        views(in: window).compactMap { $0 as? DialogView }.first { dialog in
            Self.subtree(dialog).contains { ($0 as? NSTextField)?.stringValue == title }
        }
    }

    /// The dialog titled `title`, or a failure naming the dialogs there are; it must fit the window
    /// (``requireDialogFits(_:in:)``).
    func requireDialog(_ title: String, in window: NSWindow) throws(ScenarioCheckFailure) -> DialogView {
        guard let dialog = dialog(title, in: window) else {
            throw ScenarioCheckFailure(expected: "the dialog “\(title)”", actual: dialogSummary(in: window))
        }
        try requireDialogFits(dialog, in: window)
        return dialog
    }

    /// Fails unless the card of `dialog` is shown whole in `window` and so is each button of its footer,
    /// none over another: a dialog taller or wider than the window would cut them off.
    func requireDialogFits(_ dialog: DialogView, in window: NSWindow) throws(ScenarioCheckFailure) {
        try ScenarioCheckFailure.require(dialog.window === window, "the dialog in the window", got: "in another")
        try Self.requireWhole(dialog, "the dialog's card")
        // The footer's buttons are the card's own; the body's sit inside its scroll view.
        let buttons = dialog.subviews.compactMap { $0 as? ChromeButton }.filter { !$0.isHidden }
        for button in buttons {
            try Self.requireWhole(button, "“\(button.title)” of the dialog's footer")
        }
        for (index, button) in buttons.enumerated() {
            for other in buttons[(index + 1)...] where button.frame.intersects(other.frame) {
                throw ScenarioCheckFailure(
                    expected: "“\(button.title)” and “\(other.title)” side by side",
                    actual: "one over the other: \(NSStringFromRect(button.frame)), \(NSStringFromRect(other.frame))"
                )
            }
        }
    }

    /// Fails unless the machine card in `window` is exactly as tall as its form.
    ///
    /// Nothing of the form, its footer last, lies below the card's edge, and no band of the card's lies empty under the
    /// footer, as when it kept the height of a stage before. The window must leave the card room for its form.
    func requireMachineCardFits(in window: NSWindow) throws(ScenarioCheckFailure) {
        let card = views(in: window).first { $0.accessibilityIdentifier() == MachineCard.identifier }
        guard let card else { throw ScenarioCheckFailure(expected: "a machine card", actual: summary(of: window)) }
        // The card's one view hosts the form as tall as the card may grow: the form's own height is the hosting view's
        // fitting one.
        guard let form = card.subviews.first else {
            throw ScenarioCheckFailure(expected: "the card's form", actual: "none")
        }
        let height = form.fittingSize.height.rounded(.up)
        try ScenarioCheckFailure.require(
            abs(card.frame.height - height) <= 1,
            "the card as tall as its form",
            got: "the form \(height) tall in a card \(card.frame.height) tall"
        )
    }

    /// The sidebar row of the workspace whose name reads `name`.
    func workspaceRow(_ name: String, in window: NSWindow) throws(ScenarioCheckFailure) -> WorkspaceRowView {
        let row = views(in: window).compactMap { $0 as? WorkspaceRowView }.first { row in
            Self.subtree(row).contains { ($0 as? NSTextField)?.stringValue == name }
        }
        guard let row else {
            throw ScenarioCheckFailure(
                expected: "a sidebar row named “\(name)”",
                actual: summary(of: window) + offScreenRows(in: window)
            )
        }
        return row
    }

    /// The sidebar rows not on screen in `window`, with their names and frames: ` · off screen: ws-4 (0,0,0,0)`.
    private func offScreenRows(in window: NSWindow) -> String {
        let rows = Self.windows(of: window).compactMap(\.contentView).flatMap(Self.subtree)
            .compactMap { $0 as? WorkspaceRowView }.filter { !Self.isOnScreen($0) }
        guard !rows.isEmpty else { return "" }
        let described = rows.map { row in
            let name = Self.subtree(row).compactMap { ($0 as? NSTextField)?.stringValue }.first { !$0.isEmpty }
            let hidden = row.isHiddenOrHasHiddenAncestor ? ", hidden" : ""
            return "\(name ?? "unnamed") \(NSStringFromRect(row.frame))\(hidden)"
        }
        return " · off screen: " + described.joined(separator: ", ")
    }

    /// The button of the mode rail that VoiceOver names `name`, such as `Workspaces`.
    func railButton(_ name: String, in window: NSWindow) throws(ScenarioCheckFailure) -> NSView {
        let buttons = views(in: window).filter { $0 is ModeRail || $0 is PanelRail }.flatMap(Self.subtree)
            .filter { $0.isAccessibilityElement() && $0.accessibilityRole() == .button && Self.isOnScreen($0) }
        guard let button = buttons.first(where: { $0.accessibilityLabel() == name }) else {
            throw ScenarioCheckFailure(
                expected: "a rail button “\(name)”",
                actual: "rail buttons: \(buttons.compactMap { $0.accessibilityLabel() }.joined(separator: " | "))"
            )
        }
        return button
    }

    /// Fails unless `view` is centred on the inner tab strip's line, its bottom divider aside, under the top of the
    /// window's content: the rails, the panels, the strip and the headers of the modes start there.
    func requireOnStripLine(_ view: NSView, in window: NSWindow) throws(ScenarioCheckFailure) {
        let top = try contentTop(in: window)
        // Window coordinates grow upwards: a top is a frame's maxY.
        let centre = top - view.convert(view.bounds, to: nil).midY
        let wanted = (Metrics.tabStripHeight - 1) / 2
        guard abs(centre - wanted) <= 1 else {
            throw ScenarioCheckFailure(
                expected: "\(Self.name(of: view)) centred \(wanted) under the window's content top",
                actual: "\(centre)"
            )
        }
    }

    /// Fails unless `header`, a mode's bar over its content, starts at the top of the window's content and is as
    /// tall as the inner tab strip.
    func requireStripHigh(_ header: NSView, in window: NSWindow) throws(ScenarioCheckFailure) {
        let frame = header.convert(header.bounds, to: nil)
        let top = try contentTop(in: window)
        guard abs(frame.maxY - top) <= 0.5, abs(frame.height - Metrics.tabStripHeight) <= 0.5 else {
            throw ScenarioCheckFailure(
                expected: "\(Self.name(of: header)) \(Metrics.tabStripHeight) tall at the window's content top",
                actual: "\(frame.height) tall, \(top - frame.maxY) under it"
            )
        }
    }

    /// The top of the window's content, in window coordinates: the mode rail's top.
    private func contentTop(in window: NSWindow) throws(ScenarioCheckFailure) -> CGFloat {
        guard let rail = views(in: window).first(where: { $0 is ModeRail }) else {
            throw ScenarioCheckFailure(expected: "the mode rail", actual: "none")
        }
        return rail.convert(rail.bounds, to: nil).maxY
    }

    /// The status dot on the rail button named `name`; `.hidden` while it draws nothing.
    func railDot(of name: String, in window: NSWindow) throws(ScenarioCheckFailure) -> DotStyle {
        let button = try railButton(name, in: window)
        guard let dot = Self.subtree(button).lazy.compactMap({ $0 as? StatusDotView }).first else {
            throw ScenarioCheckFailure(expected: "a status dot on the rail button “\(name)”", actual: "none")
        }
        return dot.isHiddenOrHasHiddenAncestor ? .hidden : dot.style
    }

    /// The chip in the header of the Changes panel that opens the list of targets.
    func reviewTargetChip(in window: NSWindow) throws(ScenarioCheckFailure) -> ReviewTargetChip {
        guard let chip = views(in: window).compactMap({ $0 as? ReviewTargetChip }).first else {
            throw ScenarioCheckFailure(expected: "the Review target chip on screen", actual: summary(of: window))
        }
        return chip
    }

    /// The rows of the open list of Review's targets, top to bottom, labelled `main, uncommitted`,
    /// `agent-a1b, +1  unmerged`.
    func reviewTargets(in window: NSWindow) -> [NSView] {
        let all = views(in: window)
        let popups = all.compactMap { $0 as? PopupMenu }
        return all.filter { view in
            view.accessibilityRole() == .menuItem && !popups.contains { view.isDescendant(of: $0) }
        }
        .sorted { $0.convert($0.bounds, to: nil).maxY > $1.convert($1.bounds, to: nil).maxY }
    }

    /// The rows of the open ``ProjectChoiceMenu`` in `window` top to bottom, by their titles: the projects the filter
    /// leaves, or `No projects match`, and All projects or No project.
    func projectChoiceTitles(in window: NSWindow) -> [String] {
        views(in: window).compactMap { $0 as? ProjectChoiceMenu }.flatMap(Self.subtree)
            .filter { $0.accessibilityRole() == .menuItem && !$0.isHiddenOrHasHiddenAncestor && Self.isOnScreen($0) }
            .sorted { $0.convert($0.bounds, to: nil).maxY > $1.convert($1.bounds, to: nil).maxY }
            .compactMap { $0.accessibilityLabel() }
    }

    /// The item of an open pop-up menu in `window` titled `title`, found by its accessibility label: of a
    /// ``PopupMenu`` or of another menu of the overlay, such as ``ProjectChoiceMenu``.
    func menuItem(_ title: String, in window: NSWindow) throws(ScenarioCheckFailure) -> NSView {
        let menus = views(in: window).filter { $0 is any OverlayMenu }
        guard !menus.isEmpty else { throw ScenarioCheckFailure(expected: "a menu open", actual: "no menu") }
        let items = menus.flatMap { Self.subtree($0) }.filter {
            $0.accessibilityRole() == .menuItem && Self.isOnScreen($0)
        }
        guard let item = items.first(where: { $0.accessibilityLabel() == title }) else {
            throw ScenarioCheckFailure(
                expected: "“\(title)” in the menu",
                actual: "menu items: \(items.compactMap { $0.accessibilityLabel() }.joined(separator: " | "))"
            )
        }
        return item
    }

    // MARK: - Terminals

    /// The terminal of `pane`, once the pool made one.
    func terminal(of pane: PaneModel) throws(ScenarioCheckFailure) -> TerminalView {
        guard let terminal = app.pool.existingTerminal(for: pane.id) else {
            throw ScenarioCheckFailure(expected: "a terminal for the pane", actual: "none yet")
        }
        return terminal
    }

    /// The text on screen in the terminal of `pane`.
    func screen(of pane: PaneModel) throws(ScenarioCheckFailure) -> String {
        try terminal(of: pane).readVisibleText() ?? ""
    }

    // MARK: - Failure texts

    /// The texts on screen in `window`, cut short, for a failure message.
    func summary(of window: NSWindow) -> String {
        let texts = views(in: window).compactMap { ($0 as? NSTextField)?.stringValue }.filter { !$0.isEmpty }
        let unique = texts.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        let shown = unique.prefix(40).joined(separator: " | ")
        return unique.isEmpty ? "no text on screen" : "on screen: \(shown)"
    }

    private func dialogSummary(in window: NSWindow) -> String {
        let dialogs = views(in: window).compactMap { $0 as? DialogView }
        guard !dialogs.isEmpty else { return "no dialog" }
        return dialogs.map { dialog in
            Self.subtree(dialog).compactMap { ($0 as? NSTextField)?.stringValue }.first { !$0.isEmpty } ?? "untitled"
        }.joined(separator: ", ")
    }

    /// What has the keyboard in `window`, by its type, for a failure message.
    func focus(in window: NSWindow) -> String {
        window.firstResponder.map { String(describing: type(of: $0)) } ?? "nothing"
    }

    /// `view` and every view inside it, hidden ones too.
    static func subtree(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(subtree)
    }

    /// A point of `view`, in window coordinates, where a click reaches `view` itself and none of its
    /// controls: an empty spot of a panel.
    static func emptySpot(of view: NSView) throws(ScenarioCheckFailure) -> NSPoint {
        guard let window = view.window, let content = window.contentView, let frame = content.superview else {
            throw ScenarioCheckFailure(expected: "the view in a window", actual: "a view without one")
        }
        for y in stride(from: view.bounds.midY, to: view.bounds.maxY, by: 4) {
            for x in stride(from: view.bounds.midX, to: view.bounds.maxX, by: 4) {
                let point = view.convert(NSPoint(x: x, y: y), to: nil)
                if content.hitTest(frame.convert(point, from: nil)) === view { return point }
            }
        }
        throw ScenarioCheckFailure(expected: "an empty spot of \(name(of: view))", actual: "controls everywhere")
    }

    /// True for a view the user sees: shown, in a window and laid out with some of it visible.
    ///
    /// A view added but not laid out yet has an empty frame, and AppKit gives it its superview's visible
    /// rect: the size is checked on its own.
    static func isOnScreen(_ view: NSView) -> Bool {
        !view.isHiddenOrHasHiddenAncestor && view.window != nil && !view.bounds.isEmpty && !view.visibleRect.isEmpty
    }

    /// Scrolls `view` into sight in each scroll view around it, the innermost first, as a user scrolls to
    /// what they are after, then fails unless all of it is shown (``requireWhole(_:_:)``).
    static func revealWhole(_ view: NSView, _ what: String) throws(ScenarioCheckFailure) {
        // A view the app just rebuilt has no frame until the next layout pass, which comes before any
        // scroll a user could make: it runs here, or the view would seem not shown.
        view.window?.contentView?.layoutSubtreeIfNeeded()
        scrollIntoSight(view)
        try requireWhole(view, what)
    }

    /// Scrolls `view` into sight in each scroll view around it, the innermost first, moving each the least.
    ///
    /// A scroll view moves only along an axis it has a scroller for: a user does not scroll a list sideways.
    private static func scrollIntoSight(_ view: NSView) {
        var level: NSView = view
        while let scroll = level.enclosingScrollView {
            let clip = scroll.contentView
            let rect = clip.convert(view.bounds, from: view)
            var origin = clip.bounds.origin
            if scroll.hasVerticalScroller {
                origin.y = shift(origin.y, length: clip.bounds.height, toShow: rect.minY, rect.maxY)
            }
            if scroll.hasHorizontalScroller {
                origin.x = shift(origin.x, length: clip.bounds.width, toShow: rect.minX, rect.maxX)
            }
            let target = clip.constrainBoundsRect(NSRect(origin: origin, size: clip.bounds.size)).origin
            if target != clip.bounds.origin {
                clip.scroll(to: target)
                scroll.reflectScrolledClipView(clip)
            }
            level = scroll
        }
    }

    /// Where a visible span of `length` starting at `start` goes to show `low`…`high`, moving the least:
    /// its start when it is longer than the span.
    private static func shift(_ start: CGFloat, length: CGFloat, toShow low: CGFloat, _ high: CGFloat) -> CGFloat {
        if high - low > length || low < start { return low }
        if high > start + length { return high - length }
        return start
    }

    /// Fails unless all of `view` is shown: nothing of it cut off by a view around it, and inside the
    /// window's content, under the title bar unless it is part of the title bar.
    static func requireWhole(_ view: NSView, _ what: String) throws(ScenarioCheckFailure) {
        guard let window = view.window, isOnScreen(view) else {
            throw ScenarioCheckFailure(
                expected: "\(what) laid out on screen",
                actual: "nothing of it shown, frame \(NSStringFromRect(view.frame))"
            )
        }
        // Half a point of slack: frames at fractional widths round differently.
        let slack: CGFloat = 0.5
        guard view.visibleRect.insetBy(dx: -slack, dy: -slack).contains(view.bounds) else {
            throw ScenarioCheckFailure(
                expected: "\(what) shown whole",
                actual: "\(NSStringFromRect(view.visibleRect)) of its \(NSStringFromRect(view.bounds)) shown"
            )
        }
        // The Scratch window's header is its title bar, and the system's bar there is taller than it.
        let drawsOwnBar = window.windowController is ScratchWindowController
        let inTitleBar = drawsOwnBar || sequence(first: view, next: \.superview).contains { $0 is TitleBarView }
        let area = inTitleBar ? (window.contentView?.frame ?? .zero) : window.contentLayoutRect
        let rect = view.convert(view.bounds, to: nil)
        guard area.insetBy(dx: -slack, dy: -slack).contains(rect) else {
            throw ScenarioCheckFailure(
                expected: "\(what) inside the window's content \(NSStringFromRect(area))",
                actual: "at \(NSStringFromRect(rect))"
            )
        }
    }

    /// What a failure calls `view`: its accessibility label, else its title, else its type.
    static func name(of view: NSView) -> String {
        if let label = view.accessibilityLabel(), !label.isEmpty { return "“\(label)”" }
        if let button = view as? ChromeButton, !button.title.isEmpty { return "“\(button.title)”" }
        return String(describing: type(of: view))
    }
}

/// What is on disk: the scenario's repositories and the processes the panes run.
struct DiskProbe {
    /// Where the scenario's repositories go.
    let repos: URL
    /// The scenario's own global git config, in place of the user's: only a name and an email, so a commit in a
    /// repository without its own has an author, and a repository's own, such as a sample's, wins over it.
    let gitConfig: URL
    private let runner = SystemProcessRunner()
    private static let identity = "[user]\n\tname = Drakkar Scenario\n\temail = scenario@drakkar.dev\n"

    /// Neither the user's global git config nor the system's: their hooks, signing and templates stay out.
    private var isolation: [String: String] {
        ["GIT_CONFIG_GLOBAL": gitConfig.path(percentEncoded: false), "GIT_CONFIG_NOSYSTEM": "1"]
    }

    /// Makes `repos/<name>` on branch `main` with one commit, as a user's project would be.
    func makeRepository(_ name: String) async throws -> URL {
        let folder = repos.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("# \(name)\n".utf8).write(to: folder.appending(path: "README.md"))
        try await git(["init", "-q", "-b", "main"], in: folder)
        try await git(["add", "-A"], in: folder)
        try await git(["commit", "-q", "-m", "Start \(name)"], in: folder)
        // Resolved as git prints it: /var/folders is /private/var/folders.
        return try await URL(filePath: git(["rev-parse", "--show-toplevel"], in: folder), directoryHint: .isDirectory)
    }

    /// Runs git in `folder`, with `input` on its stdin when given, and returns its output without the
    /// last newline.
    ///
    /// - Throws: ``ScenarioCheckFailure`` with git's message when it fails.
    @discardableResult
    func git(_ arguments: [String], in folder: URL, input: Data? = nil) async throws -> String {
        try writeGitConfig()
        let result = try await runner.run(
            ProcessRequest(
                executable: "/usr/bin/git",
                arguments: arguments,
                currentDirectory: folder,
                environment: isolation,
                input: input,
                timeout: .seconds(20)
            )
        )
        let output = String(bytes: result.stdout, encoding: .utf8) ?? ""
        guard result.status == 0 else {
            let message = String(bytes: result.stderr, encoding: .utf8) ?? ""
            throw ScenarioCheckFailure(
                expected: "git \(arguments.joined(separator: " ")) to succeed",
                actual: "status \(result.status): \(message.trimmingCharacters(in: .whitespacesAndNewlines))"
            )
        }
        return output.hasSuffix("\n") ? String(output.dropLast()) : output
    }

    private func writeGitConfig() throws {
        guard !FileManager.default.fileExists(atPath: gitConfig.path(percentEncoded: false)) else { return }
        try FileManager.default.createDirectory(
            at: gitConfig.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(Self.identity.utf8).write(to: gitConfig, options: .atomic)
    }

    /// The worktrees git lists for the repository at `folder`, the main checkout first.
    func worktrees(of folder: URL) async throws -> [Worktree] {
        GitParser.worktrees(try await git(["worktree", "list", "--porcelain", "-z"], in: folder), relativeTo: folder)
    }

    /// The local branches of the repository at `folder`.
    func branches(of folder: URL) async throws -> [String] {
        try await git(["branch", "--format=%(refname:short)"], in: folder).split(separator: "\n").map(String.init)
    }

    /// The repository's common git directory.
    func commonDir(of folder: URL) async throws -> URL {
        let path = try await git(["rev-parse", "--path-format=absolute", "--git-common-dir"], in: folder)
        return URL(filePath: path, directoryHint: .isDirectory)
    }

    /// True while `pid` is a live process.
    func isRunning(_ pid: Int32) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }

    /// Copies `program` into `folder` as `name` and signs the copy again, as a program of its own, such as
    /// Claude Code's `ugrep`, is: macOS reads the environment of no Apple program.
    ///
    /// - Returns: The copy.
    func signedCopy(of program: URL, as name: String, in folder: URL) async throws -> URL {
        let copy = folder.appending(path: name, directoryHint: .notDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: program, to: copy)
        let result = try await runner.run(
            ProcessRequest(
                executable: "/usr/bin/codesign",
                arguments: ["--force", "-s", "-", copy.path(percentEncoded: false)],
                timeout: .seconds(20)
            )
        )
        guard result.status == 0 else {
            throw ScenarioCheckFailure(
                expected: "\(name) signed",
                actual: String(bytes: result.stderr, encoding: .utf8) ?? ""
            )
        }
        return copy
    }

    /// The command line `pid` runs, words joined by spaces; empty when it is gone.
    func commandLine(of pid: Int32) -> String {
        DarwinProcessTable().arguments(of: pid)?.joined(separator: " ") ?? ""
    }

    /// The trashed folder whose record the trash mark `mark` in a gitdir names.
    func trashedFolder(marked mark: URL) throws -> URL {
        let record = try String(contentsOf: mark, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = FileManager.default.contents(atPath: record), let trashed = TrashedWorktree.decode(data) else {
            throw ScenarioCheckFailure(expected: "a trash record at \(record)", actual: "none")
        }
        return trashed.trashedFolder
    }

    /// True when `url` exists.
    func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
    }

    /// The user's own `~/.zsh_history`, from the user database: the scenario's `HOME` is its own.
    var userShellHistory: URL {
        let home = getpwuid(getuid()).flatMap { $0.pointee.pw_dir.map { String(cString: $0) } } ?? NSHomeDirectory()
        return URL(filePath: home, directoryHint: .isDirectory).appending(path: ".zsh_history")
    }

    /// Size and modification time of `url`, read without opening it; `nil` when there is no such file.
    func stamp(of url: URL) -> FileStamp? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false)),
            let size = attributes[.size] as? Int,
            let modified = attributes[.modificationDate] as? Date
        else { return nil }
        return FileStamp(size: size, modified: modified)
    }
}

/// What a file looked like, to tell that nothing wrote to it.
struct FileStamp: Equatable, CustomStringConvertible {
    let size: Int
    let modified: Date

    var description: String { "\(size) bytes, modified \(modified.ISO8601Format())" }
}

/// The sizes the dialogs of a window change to once they are on screen, as the user sees them grow or shrink.
///
/// A dialog that opens at its full size adds none. A resize of the window changes them too: watch one step.
final class DialogResizes: NSObject {
    /// `from → to` of each change, in order.
    private(set) var changes: [String] = []
    /// The size each dialog had last, from the one it was given before it was shown.
    private var sizes: [ObjectIdentifier: NSSize] = [:]
    private weak var window: NSWindow?

    init(in window: NSWindow) {
        self.window = window
        super.init()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(frameChanged),
            name: NSView.frameDidChangeNotification,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    /// Stops watching: later changes, such as those of a resized window, are left out.
    func stop() {
        window = nil
    }

    // Views post it on the main thread, where they are resized.
    @objc private func frameChanged(_ note: Notification) {
        guard let dialog = note.object as? DialogView else { return }
        let id = ObjectIdentifier(dialog)
        let size = dialog.frame.size
        defer { sizes[id] = size }
        guard dialog.window === window, let last = sizes[id], last != size else { return }
        changes.append("\(NSStringFromSize(last)) → \(NSStringFromSize(size))")
    }
}
#endif
