#if DEBUG
import AppKit
import DrakkarCore
import Foundation

/// One element of a window's accessibility tree, as VoiceOver reads it: a SwiftUI button has no view
/// of its own, only this.
///
/// SwiftUI's elements answer the accessibility methods without declaring `NSAccessibilityProtocol`,
/// so they are asked by selector, through `AnyObject`.
struct AccessibleElement {
    let object: AnyObject
    /// How deep in the tree it is, the window's content view at 0.
    let depth: Int

    var role: NSAccessibility.Role? {
        object.accessibilityRole?() ?? nil
    }

    /// The label, else the title, else the value as text: what VoiceOver says first.
    var name: String {
        if let label = object.accessibilityLabel?() ?? nil, !label.isEmpty { return label }
        if let title = object.accessibilityTitle?() ?? nil, !title.isEmpty { return title }
        if let value = value { return value }
        return ""
    }

    /// The value as text, such as `on` of a switch.
    var value: String? {
        let value: Any?? = object.accessibilityValue?()
        return (value ?? nil).map { "\($0)" }
    }

    var isEnabled: Bool {
        object.isAccessibilityEnabled?() ?? true
    }

    /// True for the chosen one of a group, such as the mode a segmented control shows.
    var isSelected: Bool {
        object.isAccessibilitySelected?() ?? false
    }

    var children: [Any] {
        (object.accessibilityChildren?() ?? nil) ?? []
    }

    /// Presses it as VoiceOver does; false when it refuses.
    func press() -> Bool {
        object.accessibilityPerformPress?() ?? false
    }

    /// True when its name is `text`, or begins with `text` followed by the rest of its texts.
    func reads(_ text: String) -> Bool {
        name == text || name.hasPrefix(text + ", ")
    }

    var description: String {
        "\(role?.rawValue ?? "?") “\(name)”"
    }

    /// Has SwiftUI build its accessibility tree, as it does once VoiceOver or another assistive app
    /// asks for it; before that a hosting view has no children.
    static func exposeSwiftUI() {
        // The attribute VoiceOver sets on an app; `accessibilitySetValue(_:forAttribute:)` is the only
        // setter AppKit has for it, deprecated, so it is sent by selector.
        let attribute = "AXEnhancedUserInterface" as NSString
        _ = NSApp.perform(
            NSSelectorFromString("accessibilitySetValue:forAttribute:"),
            with: NSNumber(value: true),
            with: attribute
        )
    }

    /// Every element of the accessibility tree of `window` in reading order, SwiftUI's included.
    static func all(in window: NSWindow) -> [AccessibleElement] {
        guard let content = window.contentView else { return [] }
        var found: [AccessibleElement] = []
        var seen = Set<ObjectIdentifier>()
        func walk(_ object: AnyObject, depth: Int) {
            guard seen.insert(ObjectIdentifier(object)).inserted, depth < 80 else { return }
            let element = AccessibleElement(object: object, depth: depth)
            found.append(element)
            for child in element.children { walk(child as AnyObject, depth: depth + 1) }
        }
        walk(content, depth: 0)
        return found
    }
}

extension UIProbe {
    /// Has SwiftUI build its accessibility tree (``AccessibleElement/exposeSwiftUI()``).
    func exposeSwiftUIAccessibility() {
        AccessibleElement.exposeSwiftUI()
    }

    /// Every element of the accessibility tree of `window` in reading order, SwiftUI's included.
    func accessibleElements(in window: NSWindow) -> [AccessibleElement] {
        AccessibleElement.all(in: window)
    }

    /// The buttons of `window` that read `name`, SwiftUI's included, in reading order.
    ///
    /// SwiftUI names a button by all its texts, `Strict review, not used`: the first of them counts.
    func accessibleButtons(_ name: String, in window: NSWindow) -> [AccessibleElement] {
        accessibleElements(in: window).filter { $0.role == .button && $0.reads(name) }
    }

    /// The first button of `window` that reads `name`, or a failure listing the buttons there are.
    func accessibleButton(_ name: String, in window: NSWindow) throws(ScenarioCheckFailure) -> AccessibleElement {
        guard let button = accessibleButtons(name, in: window).first else {
            throw ScenarioCheckFailure(expected: "a “\(name)” button", actual: buttonSummary(in: window))
        }
        return button
    }

    /// The first button after the text `label` in reading order, such as the field after its name.
    func accessibleButton(after label: String, in window: NSWindow) throws(ScenarioCheckFailure) -> AccessibleElement {
        let elements = accessibleElements(in: window)
        guard let index = elements.firstIndex(where: { $0.role == .staticText && $0.name == label }),
            let button = elements[(index + 1)...].first(where: { $0.role == .button })
        else {
            throw ScenarioCheckFailure(expected: "a button after “\(label)”", actual: buttonSummary(in: window))
        }
        return button
    }

    /// The rows of the drawn list VoiceOver calls `label`, as it reads them: the Sessions list, the matches
    /// of Find in files or of Checkout tag or revision.
    ///
    /// - Parameters:
    ///   - label: The list's accessibility label.
    ///   - window: The window it is in.
    ///   - container: The view to look in, such as a panel or a dialog; the whole window when `nil`.
    /// - Returns: The rows top to bottom, `nil` while no such list is on screen.
    func drawnRows(
        inListLabeled label: String,
        in window: NSWindow,
        inside container: NSView? = nil
    ) -> [AccessibleElement]? {
        let list = views(in: window).first { view in
            view.accessibilityRole() == .list && view.accessibilityLabel() == label
                && container.map { view.isDescendant(of: $0) } != false
        }
        guard let list else { return nil }
        return (list.accessibilityChildren() ?? []).map { AccessibleElement(object: $0 as AnyObject, depth: 0) }
            .filter { $0.role == .button }
    }

    /// The row named `name` of the drawn list VoiceOver calls `label` (``drawnRows(inListLabeled:in:inside:)``),
    /// or a failure listing the rows there are.
    func drawnRow(
        _ name: String,
        inListLabeled label: String,
        in window: NSWindow,
        inside container: NSView? = nil
    ) throws(ScenarioCheckFailure) -> AccessibleElement {
        let rows = drawnRows(inListLabeled: label, in: window, inside: container)
        guard let row = rows?.first(where: { $0.name == name }) else {
            throw ScenarioCheckFailure(
                expected: "a “\(name)” row in \(label)",
                actual: rows.map { "rows: \($0.map(\.name).joined(separator: " | "))" } ?? "no \(label) list"
            )
        }
        return row
    }

    /// True when some element of `window` reads exactly `text`.
    func showsText(_ text: String, in window: NSWindow) -> Bool {
        accessibleElements(in: window).contains { $0.name == text }
    }

    /// Whether `window` shows a text that starts with `start`: a sentence whose quieter end is part of the same text.
    func showsText(startingWith start: String, in window: NSWindow) -> Bool {
        accessibleElements(in: window).contains { $0.name.hasPrefix(start) }
    }

    /// The texts read after the first element of `window` that reads `anchor`, in reading order, up to `count`
    /// of them: the lines under a head or a button, such as the groups and rows of a yellow Allow box.
    func texts(after anchor: String, count: Int, in window: NSWindow) -> [String] {
        let elements = accessibleElements(in: window)
        guard let start = elements.firstIndex(where: { $0.name == anchor }) else { return [] }
        return Array(elements[(start + 1)...].filter { $0.role == .staticText }.map(\.name).prefix(count))
    }

    /// The names of the buttons of `window`, cut short, for a failure message.
    func buttonSummary(in window: NSWindow) -> String {
        let names = accessibleElements(in: window).filter { $0.role == .button }.map(\.name).filter { !$0.isEmpty }
        return names.isEmpty ? "no button" : "buttons: \(names.prefix(60).joined(separator: " | "))"
    }

    /// The whole tree of `window`, one element a line, for a report while writing a scenario.
    func accessibilityDump(of window: NSWindow) -> String {
        accessibleElements(in: window).map { String(repeating: " ", count: $0.depth) + $0.description }
            .joined(separator: "\n")
    }
}

extension UserInput {
    /// Presses an element of the accessibility tree, such as a SwiftUI button, as VoiceOver does.
    ///
    /// - Throws: ``ScenarioCheckFailure`` when it is disabled or refuses the press.
    func press(_ element: AccessibleElement) throws(ScenarioCheckFailure) {
        guard element.isEnabled, element.press() else {
            throw ScenarioCheckFailure(expected: "\(element.description) pressed", actual: "disabled or not pressable")
        }
    }

    /// Opens the menu of `view` as VoiceOver's Show Menu does, as a right click opens it.
    ///
    /// - Throws: ``ScenarioCheckFailure`` when the view is not shown whole, after scrolling to it, or
    ///   has no menu.
    func showMenu(of view: NSView) throws(ScenarioCheckFailure) {
        try UIProbe.revealWhole(view, UIProbe.name(of: view))
        guard view.accessibilityPerformShowMenu() else {
            throw ScenarioCheckFailure(expected: "the menu of \(UIProbe.name(of: view))", actual: "no menu")
        }
    }
}
#endif
