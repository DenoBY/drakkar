import AppKit
import DrakkarCore
import Testing

@testable import DrakkarState
@testable import DrakkarUI

/// The popovers under the Git log's filter chips: the search, clicks and VoiceOver presses on their drawn
/// rows, the checks of the Paths filter and the range of the Date filter.
@MainActor
@Suite("Git log filter popovers", .timeLimit(.minutes(2)))
struct FilterPopoverTests {
    /// What the popover's choices change, as the Git log's filters would.
    private final class Choices {
        var branch: String?
        var paths: [String] = []
        var openFolders: Set<String> = []
        var rangeOpen = false
        var closes = 0
    }

    /// A popover shown under a chip in a window.
    private struct Shown {
        let window: NSWindow
        let popover: FilterPopover
        let choices: Choices

        var list: DrawnList? { find(DrawnList.self, in: popover) }

        var field: NSTextField? { find(NSTextField.self, in: popover) }

        /// The view that draws the rows and holds their elements to VoiceOver.
        var canvas: NSView? {
            list?.subviews.first.flatMap { ($0 as? NSScrollView)?.documentView?.subviews.last }
        }

        var elements: [NSAccessibilityElement] {
            (canvas?.accessibilityChildren() ?? []).compactMap { $0 as? NSAccessibilityElement }
        }

        var labels: [String] { elements.compactMap { $0.accessibilityLabel() } }

        func element(_ label: String) -> NSAccessibilityElement? {
            elements.first { $0.accessibilityLabel() == label }
        }

        var isOpen: Bool { popover.superview != nil }

        func settle() {
            Bench.settle(window)
        }

        func type(_ text: String) {
            guard let field else { return }
            field.stringValue = text
            field.delegate?.controlTextDidChange?(
                Notification(name: NSControl.textDidChangeNotification, object: field)
            )
        }

        func command(_ selector: Selector) -> Bool {
            guard let field else { return false }
            return field.delegate?.control?(field, textView: NSTextView(), doCommandBy: selector) ?? false
        }

        /// Clicks the row VoiceOver calls `label`, `x` points from its left edge.
        func click(_ label: String, x: CGFloat = 60) throws {
            let canvas = try #require(canvas)
            let row = try #require(element(label)).accessibilityFrameInParentSpace()
            let point = canvas.convert(NSPoint(x: row.minX + x, y: row.midY), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try #require(
                    NSEvent.mouseEvent(
                        with: type,
                        location: point,
                        modifierFlags: [],
                        timestamp: 0,
                        windowNumber: window.windowNumber,
                        context: nil,
                        eventNumber: 0,
                        clickCount: 1,
                        pressure: 1
                    )
                )
                if type == .leftMouseDown { canvas.mouseDown(with: event) } else { canvas.mouseUp(with: event) }
            }
            settle()
        }
    }

    /// The branches and the tag; `main` is checked out.
    private static let refs: [(name: String, kind: Ref.Kind)] = [
        ("main", .local), ("feature/cart", .local), ("origin/main", .remote), ("v1.0", .tag),
    ]

    /// The rows the Branch filter makes, as the Git log does.
    private static func branchContent(_ query: String, _ choices: Choices) -> PopoverContent {
        var rows: [PopoverRow] = [
            .option(
                title: "All branches",
                icon: .list,
                iconColor: Theme.Color.textMuted,
                note: nil,
                isOn: choices.branch == nil
            ) {
                choices.branch = nil
            },
            .divider,
        ]
        for (title, kind) in [("LOCAL", Ref.Kind.local), ("REMOTE", .remote), ("TAGS", .tag)] {
            let refs = refs.filter {
                $0.kind == kind && (query.isEmpty || $0.name.localizedCaseInsensitiveContains(query))
            }
            guard !refs.isEmpty else { continue }
            rows.append(.label(title))
            for ref in refs {
                rows.append(
                    .option(
                        title: ref.name,
                        icon: kind == .tag ? .tag : .branch,
                        iconColor: Theme.Color.statusRemote,
                        note: ref.name == "main" ? "HEAD" : nil,
                        isOn: choices.branch == ref.name
                    ) { choices.branch = ref.name }
                )
            }
        }
        return PopoverContent(search: "Search branches", rows: rows)
    }

    /// The Paths filter over `src/` with two files and a root file.
    private static func pathContent(_ query: String, _ choices: Choices) -> PopoverContent {
        let toggle: (String) -> () -> Void = { path in
            {
                if choices.paths.contains(path) {
                    choices.paths.removeAll { $0 == path }
                } else {
                    choices.paths.append(path)
                }
            }
        }
        let open = choices.openFolders.contains("src/")
        let files = ["src/a.swift", "src/b.swift"]
        let some = files.contains { choices.paths.contains($0) }
        var rows: [PopoverRow] = [
            .check(
                title: "src/",
                icon: .folder,
                indent: 0,
                state: some ? .some : .none,
                isOpen: open,
                toggle: toggle("src/"),
                expand: { choices.openFolders.formSymmetricDifference(["src/"]) }
            )
        ]
        if open {
            for file in files {
                rows.append(
                    .check(
                        title: String(file.dropFirst(4)),
                        icon: .file,
                        indent: 24,
                        state: choices.paths.contains(file) ? .all : .none,
                        isOpen: nil,
                        toggle: toggle(file),
                        expand: {}
                    )
                )
            }
        }
        rows.append(
            .check(
                title: "README.md",
                icon: .file,
                indent: 0,
                state: choices.paths.contains("README.md") ? .all : .none,
                isOpen: nil,
                toggle: toggle("README.md"),
                expand: {}
            )
        )
        return PopoverContent(
            search: "Find a file or folder",
            rows: rows,
            footer: .hint("Shows commits that touch any checked path")
        )
    }

    /// The Date filter: presets, `Select…`, and the range once it is open.
    private static func dateContent(_ query: String, _ choices: Choices) -> PopoverContent {
        PopoverContent(
            rows: [
                .option(title: "Last 7 days", icon: .clock, iconColor: Theme.Color.textMuted, note: nil, isOn: false) {
                },
                .divider,
                .expander(title: "Select…", icon: .calendar, note: "a range of days", isOn: false) {
                    choices.rangeOpen.toggle()
                },
            ],
            footer: choices.rangeOpen ? .range(from: "01.10.26", to: "02.10.26") { _, _ in } : nil
        )
    }

    private func show(
        _ label: String,
        width: CGFloat = 270,
        content: @escaping (String, Choices) -> PopoverContent
    ) throws -> Shown {
        let page = FlippedView()
        let window = Bench.window(with: page, size: NSSize(width: 600, height: 500))
        let chip = NSView(frame: NSRect(x: 20, y: 20, width: 80, height: 26))
        page.addSubview(chip)
        let choices = Choices()
        let popover = FilterPopover(width: width, label: label) { query in content(query, choices) }
        popover.show(under: chip) { choices.closes += 1 }
        let shown = Shown(window: window, popover: popover, choices: choices)
        shown.settle()
        try #require(shown.isOpen)
        return shown
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<500 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    @Test("Group labels read as text and dividers not at all; each branch is a button reading its note")
    func spoken() throws {
        let shown = try show("Branch", content: Self.branchContent)
        let elements = shown.elements
        #expect(
            shown.labels == ["All branches", "LOCAL", "main", "feature/cart", "REMOTE", "origin/main", "TAGS", "v1.0"]
        )
        #expect(
            elements.map { $0.accessibilityRole() == .staticText } == [
                false, true, false, false, true, false, true, false,
            ]
        )
        #expect(shown.element("main")?.accessibilityValue() as? String == "HEAD")
        #expect(shown.element("All branches")?.accessibilityValue() as? String == "selected")
        #expect(shown.canvas?.accessibilityLabel() == "Branch")
        withExtendedLifetime(shown.window) {}
    }

    @Test("Typing filters the branches after a pause; the search field stays where it is")
    func filter() async throws {
        let shown = try show("Branch", content: Self.branchContent)
        let field = try #require(shown.field)
        let row = field.superview
        shown.type("MAIN")
        #expect(await eventually { shown.labels == ["All branches", "LOCAL", "main", "REMOTE", "origin/main"] })
        #expect(field.superview === row && field.window === shown.window)
        shown.type("nothing")
        #expect(await eventually { shown.labels == ["All branches"] })
        shown.type("")
        #expect(await eventually { shown.labels.count == 8 })
        withExtendedLifetime(shown.window) {}
    }

    @Test("A click on a branch picks it and closes the popover")
    func click() throws {
        let shown = try show("Branch", content: Self.branchContent)
        try shown.click("feature/cart")
        #expect(shown.choices.branch == "feature/cart")
        #expect(shown.choices.closes == 1 && !shown.isOpen)
        withExtendedLifetime(shown.window) {}
    }

    @Test("A VoiceOver press picks a branch as a click does")
    func press() throws {
        let shown = try show("Branch", content: Self.branchContent)
        #expect(shown.element("v1.0")?.accessibilityPerformPress() == true)
        #expect(shown.choices.branch == "v1.0")
        #expect(shown.choices.closes == 1 && !shown.isOpen)
        withExtendedLifetime(shown.window) {}
    }

    @Test("The chosen branch reads as selected with no fill of its own; the fill follows the pointer, as in a menu")
    func chosen() throws {
        let shown = try show("Branch", content: Self.branchContent)
        shown.choices.branch = "origin/main"
        shown.popover.rebuild()
        shown.settle()
        #expect(shown.element("origin/main")?.accessibilityValue() as? String == "selected")
        #expect(shown.element("All branches")?.accessibilityValue() == nil)
        let list = try #require(shown.list)
        let fill = try #require(list.subviews.first.flatMap { ($0 as? NSScrollView)?.documentView?.subviews.first })
        #expect(fill.isHidden)
        let canvas = try #require(shown.canvas)
        let row = try #require(shown.element("feature/cart")?.accessibilityFrameInParentSpace())
        let point = canvas.convert(NSPoint(x: row.midX, y: row.midY), to: nil)
        let move = try #require(
            NSEvent.mouseEvent(
                with: .mouseMoved,
                location: point,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: shown.window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 0,
                pressure: 0
            )
        )
        canvas.mouseMoved(with: move)
        #expect(!fill.isHidden && fill.frame == row.offsetBy(dx: 0, dy: canvas.frame.minY))
        canvas.mouseExited(with: move)
        #expect(fill.isHidden)
        withExtendedLifetime(shown.window) {}
    }

    @Test("Return and the arrows stay with the search field; Esc closes the popover")
    func keys() throws {
        let shown = try show("Branch", content: Self.branchContent)
        #expect(!shown.command(#selector(NSResponder.moveDown(_:))))
        #expect(!shown.command(#selector(NSResponder.moveUp(_:))))
        #expect(!shown.command(#selector(NSResponder.insertNewline(_:))))
        #expect(shown.isOpen && shown.choices.branch == nil)
        #expect(shown.command(#selector(NSResponder.cancelOperation(_:))))
        #expect(shown.choices.closes == 1 && !shown.isOpen)
        withExtendedLifetime(shown.window) {}
    }

    @Test("Rows that look the same are not drawn again; another choice is")
    func sameRows() throws {
        let shown = try show("Branch", content: Self.branchContent)
        let list = try #require(shown.list)
        let draw = list.drawItem
        var drawn = 0
        list.drawItem = { index, rect, isSelected, view in
            drawn += 1
            draw?(index, rect, isSelected, view)
        }
        shown.popover.rebuild()
        shown.settle()
        #expect(drawn == 0)
        shown.choices.branch = "main"
        shown.popover.rebuild()
        shown.settle()
        #expect(drawn > 0)
        withExtendedLifetime(shown.window) {}
    }

    @Test("Paths: the chevron opens a folder, a click elsewhere checks a path, and several stay checked")
    func checks() throws {
        let shown = try show("Paths", width: 280, content: Self.pathContent)
        #expect(shown.labels == ["src/", "README.md"])
        #expect(shown.element("src/")?.accessibilityValue() as? String == "not checked, collapsed")
        try shown.click("src/", x: 6)
        #expect(shown.labels == ["src/", "a.swift", "b.swift", "README.md"])
        #expect(shown.choices.paths.isEmpty)
        try shown.click("a.swift")
        try shown.click("README.md")
        #expect(shown.choices.paths == ["src/a.swift", "README.md"])
        #expect(shown.isOpen && shown.choices.closes == 0)
        #expect(shown.element("a.swift")?.accessibilityValue() as? String == "checked")
        #expect(shown.element("src/")?.accessibilityValue() as? String == "partly checked, expanded")
        // A press checks, as a click past the chevron does.
        #expect(shown.element("b.swift")?.accessibilityPerformPress() == true)
        #expect(shown.choices.paths == ["src/a.swift", "README.md", "src/b.swift"])
        withExtendedLifetime(shown.window) {}
    }

    @Test("Paths: the search sits above the rows and the hint under them, all scrolling together")
    func headerAndFooter() throws {
        let shown = try show("Paths", width: 280, content: Self.pathContent)
        let canvas = try #require(shown.canvas)
        let document = try #require(canvas.superview)
        let search = try #require(shown.field?.superview)
        #expect(search.superview === document && search.frame.minY == 0 && search.frame.height == 30)
        #expect(canvas.frame.minY == 30 && canvas.frame.height == 52)
        let hint = try #require(document.subviews.first { $0 !== search && $0 !== canvas && $0.frame.minY > 0 })
        #expect(hint.frame.minY == canvas.frame.maxY)
        #expect(shown.popover.frame.height == min(262, document.frame.height + 12))
        // The scroller lies at the popover's edge; the rows keep their padding, whatever the system's style.
        let scroll = try #require(document.enclosingScrollView)
        let width = document.frame.width
        #expect(width == 268)
        #expect(scroll.convert(scroll.bounds, to: shown.popover).maxX == 280 - shown.popover.borderWidth)
        scroll.scrollerStyle = .legacy
        scroll.tile()
        #expect(document.frame.width == width)
        #expect(search.frame.width == width && hint.frame.width == width)
        withExtendedLifetime(shown.window) {}
    }

    @Test("Paths: VoiceOver opens and closes a folder with its own action; the press still checks")
    func voiceOverExpand() throws {
        let shown = try show("Paths", width: 280, content: Self.pathContent)
        let folder = try #require(shown.element("src/"))
        let expand = try #require(folder.accessibilityCustomActions()?.first)
        #expect(folder.accessibilityCustomActions()?.map(\.name) == ["Expand"])
        #expect(shown.element("README.md")?.accessibilityCustomActions()?.isEmpty != false)
        #expect(expand.handler?() == true)
        #expect(shown.labels == ["src/", "a.swift", "b.swift", "README.md"])
        #expect(shown.choices.paths.isEmpty)
        let opened = try #require(shown.element("src/"))
        #expect(opened.accessibilityValue() as? String == "not checked, expanded")
        #expect(opened.accessibilityCustomActions()?.map(\.name) == ["Collapse"])
        #expect(opened.accessibilityCustomActions()?.first?.handler?() == true)
        #expect(shown.labels == ["src/", "README.md"])
        withExtendedLifetime(shown.window) {}
    }

    @Test("Date: Select… keeps the popover open and shows the range under the rows")
    func expander() throws {
        let shown = try show("Date", content: Self.dateContent)
        let before = shown.popover.frame.height
        #expect(shown.labels == ["Last 7 days", "Select…"])
        try shown.click("Select…")
        #expect(shown.choices.rangeOpen && shown.isOpen)
        #expect(shown.popover.frame.height > before)
        #expect(find(ChromeButton.self, in: shown.popover) != nil)
        withExtendedLifetime(shown.window) {}
    }

    @Test("Date: a refresh while the range is open keeps the typed day in its field")
    func rangeSurvivesRefresh() throws {
        let shown = try show("Date", content: Self.dateContent)
        try shown.click("Select…")
        let field = try #require(find(FieldBox.self, in: shown.popover)?.field)
        field.stringValue = "05.10.26"
        // The Git log reads the content again on every render, as after a background git refresh.
        shown.popover.rebuild()
        shown.settle()
        #expect(find(FieldBox.self, in: shown.popover)?.field === field)
        #expect(field.stringValue == "05.10.26" && field.window === shown.window)
        withExtendedLifetime(shown.window) {}
    }

    @Test(
        "Date: the range's fields start under the icons, a ✓ column only when a choice is on, and Apply ends at the inset"
    )
    func rangeLayout() throws {
        for isOn in [false, true] {
            let shown = try show("Date") { _, choices in
                choices.rangeOpen = true
                return PopoverContent(
                    rows: [
                        .option(
                            title: "Last 7 days",
                            icon: .clock,
                            iconColor: Theme.Color.textMuted,
                            note: nil,
                            isOn: isOn
                        ) {
                        }
                    ],
                    footer: .range(from: "01.10.26", to: "02.10.26") { _, _ in }
                )
            }
            let from = try #require(find(FieldBox.self, in: shown.popover))
            let row = try #require(from.superview)
            let apply = try #require(find(ChromeButton.self, in: row))
            let icons = DesignTokens.Space.s8 + (isOn ? 14 + DesignTokens.Space.s8 : 0)
            #expect(abs(from.frame.minX - icons) < 0.01)
            #expect(abs(apply.frame.maxX - (row.bounds.width - DesignTokens.Space.s8)) < 0.01)
            withExtendedLifetime(shown.window) {}
        }
    }
}

private func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
    if let match = view as? T { return match }
    for child in view.subviews {
        if let match = find(type, in: child) { return match }
    }
    return nil
}
