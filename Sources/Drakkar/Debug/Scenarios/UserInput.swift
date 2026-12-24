#if DEBUG
import AppKit
import DrakkarCore
import DrakkarUI
import Foundation

/// What a user does, done the way AppKit delivers it: Finder's open event, key presses routed as the
/// keyboard's are, clicks through the window's hit testing.
///
/// Key presses and clicks go to a given window rather than to whatever is key: the app may not be
/// active while the script runs, and the user's own typing must never land in it.
struct UserInput {
    let app: ScenarioApp

    /// Hands `folders` to the app as Finder, the Dock and `open -a` do: `application(_:open:)`.
    func openFromFinder(_ folders: URL...) {
        app.delegate.application(NSApp, open: folders)
    }

    // MARK: - Keyboard

    /// Presses a key combination as the keyboard does: the window's views get it first, then the menu
    /// bar's item with that shortcut, validated and sent along the window's responder chain.
    ///
    /// - Parameters:
    ///   - key: The key as the menu spells it: `w`, `N` for ⇧N, `d`.
    ///   - modifiers: The modifiers held, ⇧ included.
    ///   - window: The window the press goes to.
    /// - Throws: ``ScenarioCheckFailure`` when nothing takes the press or its menu item is disabled.
    func press(_ key: String, _ modifiers: NSEvent.ModifierFlags, in window: NSWindow) throws(ScenarioCheckFailure) {
        let shortcut = KeyShortcut(key: key, modifiers: modifiers)
        guard let event = keyEvent(.keyDown, characters: key, modifiers: shortcut.modifiers, in: window) else {
            throw ScenarioCheckFailure(expected: "a key event for \(shortcut)", actual: "none")
        }
        if window.performKeyEquivalent(with: event) { return }
        guard let item = NSApp.mainMenu.flatMap({ Self.item(for: shortcut, in: $0) }), let action = item.action else {
            throw ScenarioCheckFailure(expected: "a menu item for \(shortcut)", actual: "none")
        }
        try Self.perform(item, action: action, in: window)
    }

    /// Chooses an item of the menu bar, such as `File`, `New Claude Tab`, as a click on it does.
    ///
    /// - Throws: ``ScenarioCheckFailure`` when there is no such item or it is disabled.
    func choose(_ menu: String, _ title: String, in window: NSWindow) throws(ScenarioCheckFailure) {
        let item = NSApp.mainMenu?.items.first { $0.title == menu }?.submenu?.items.first { $0.title == title }
        guard let item, let action = item.action else {
            throw ScenarioCheckFailure(expected: "\(menu) › \(title) in the menu bar", actual: "no such item")
        }
        try Self.perform(item, action: action, in: window)
    }

    func openReview(in window: NSWindow) throws(ScenarioCheckFailure) {
        try choose("View", "Review", in: window)
        let project = (window.windowController as? ProjectWindowController)?.project
        let hidOpenPanel = project?.viewState.isChangesPanelOnScreen == false
        if hidOpenPanel { try choose("View", "Review", in: window) }
    }

    /// Validates `item` with its target in the window's responder chain and sends its action there.
    private static func perform(_ item: NSMenuItem, action: Selector, in window: NSWindow) throws(ScenarioCheckFailure)
    {
        guard let target = target(for: action, in: window) else {
            throw ScenarioCheckFailure(expected: "a target for \(item.title)", actual: "none in the responder chain")
        }
        let enabled = (target as? NSMenuItemValidation)?.validateMenuItem(item) ?? true
        guard enabled else {
            throw ScenarioCheckFailure(expected: "\(item.title) enabled", actual: "disabled")
        }
        NSApp.sendAction(action, to: target, from: item)
    }

    /// Types `text` as key presses into the window's focused view; `\n` presses Return.
    func type(_ text: String, in window: NSWindow) {
        for character in text {
            let characters = character == "\n" ? "\r" : String(character)
            let modifiers: NSEvent.ModifierFlags = KeyCodes.isShifted(characters) ? .shift : []
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                guard let event = keyEvent(type, characters: characters, modifiers: modifiers, in: window) else {
                    continue
                }
                window.sendEvent(event)
            }
        }
    }

    /// Lets the app's event loop turn once, as a real key does.
    ///
    /// `window.sendEvent` goes past the loop, and only the loop ends the undo step of what was typed. Wait for
    /// ``UndoManager/groupingLevel`` 0 in `expect`.
    func endEvent() {
        let event = NSEvent.otherEvent(
            with: .applicationDefined,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            subtype: 0,
            data1: 0,
            data2: 0
        )
        if let event { NSApp.postEvent(event, atStart: false) }
    }

    /// Presses a key combination whose menu item may be off where the press goes, such as ⇧⌘← (Focus Pane ›
    /// Left) in the editor: as the keyboard does, an item that is off passes the press on to the focused view.
    ///
    /// - Throws: ``ScenarioCheckFailure`` when nothing takes the press.
    func pressPastMenu(_ key: String, _ modifiers: NSEvent.ModifierFlags, in window: NSWindow)
        throws(ScenarioCheckFailure)
    {
        do throws(ScenarioCheckFailure) {
            try press(key, modifiers, in: window)
        } catch let error where error.actual == "disabled" {
            pressInFocus(key, modifiers, in: window)
        }
    }

    /// Presses a key combination that no menu item has, such as the diff's ⌥⌘Z: down and up in `window`,
    /// to its focused view, as the keyboard sends it.
    func pressInFocus(_ key: String, _ modifiers: NSEvent.ModifierFlags, in window: NSWindow) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = keyEvent(type, characters: key, modifiers: modifiers, in: window) else { continue }
            window.sendEvent(event)
        }
    }

    /// Posts a key press to the app's event queue, the one path a local event monitor sees, as the keyboard does.
    func postKey(_ key: String, _ modifiers: NSEvent.ModifierFlags, in window: NSWindow) {
        guard let event = keyEvent(.keyDown, characters: key, modifiers: modifiers, in: window) else { return }
        NSApp.postEvent(event, atStart: false)
    }

    /// Posts a key press as ``postKey(_:_:in:)`` does and returns what tells once the app took it: a press that
    /// changes nothing shows nothing, and a check of that could run before the press arrived.
    func postKeyWatched(_ key: String, _ modifiers: NSEvent.ModifierFlags, in window: NSWindow) -> PostedKey {
        let posted = PostedKey()
        guard let event = keyEvent(.keyDown, characters: key, modifiers: modifiers, in: window) else { return posted }
        NSApp.postEvent(event, atStart: false)
        posted.follow(in: window)
        return posted
    }

    private func keyEvent(
        _ type: NSEvent.EventType,
        characters: String,
        modifiers: NSEvent.ModifierFlags,
        in window: NSWindow
    ) -> NSEvent? {
        NSEvent.keyEvent(
            with: type,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: KeyCodes.code(for: characters)
        )
    }

    /// The enabled-or-not menu item whose key equivalent is `shortcut`.
    private static func item(for shortcut: KeyShortcut, in menu: NSMenu) -> NSMenuItem? {
        for item in menu.items {
            if let submenu = item.submenu, let found = Self.item(for: shortcut, in: submenu) { return found }
            if !item.keyEquivalent.isEmpty,
                KeyShortcut(key: item.keyEquivalent, modifiers: item.keyEquivalentModifierMask) == shortcut
            {
                return item
            }
        }
        return nil
    }

    /// The first object that handles `action` from the window's first responder on, as AppKit looks
    /// for the target of a menu item when the window is key: views, the window, its controller and
    /// delegate, then the app and its delegate.
    private static func target(for action: Selector, in window: NSWindow) -> AnyObject? {
        var responder: NSResponder? = window.firstResponder ?? window
        while let current = responder {
            if current.responds(to: action) { return current }
            responder = current.nextResponder
        }
        let others: [AnyObject?] = [window.delegate, NSApp, NSApp.delegate]
        return others.compactMap(\.self).first { $0.responds(to: action) }
    }

    // MARK: - Pointer

    /// Right-clicks the middle of `view` through its window, as for a context menu: the press goes to
    /// whatever the window finds there.
    ///
    /// A right click reaches a window of an app that is not active; for a left click see ``press(_:)``.
    ///
    /// - Throws: ``ScenarioCheckFailure`` when the view is in no window or not shown whole, after scrolling
    ///   to it (``UIProbe/revealWhole(_:_:)``): a user cannot click what they do not see.
    func rightClick(_ view: NSView) throws(ScenarioCheckFailure) {
        guard let window = view.window else {
            throw ScenarioCheckFailure(expected: "the view in a window", actual: "a view without one")
        }
        try UIProbe.revealWhole(view, UIProbe.name(of: view))
        let location = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        for type in [NSEvent.EventType.rightMouseDown, .rightMouseUp] {
            guard
                let event = NSEvent.mouseEvent(
                    with: type,
                    location: location,
                    modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber,
                    context: nil,
                    eventNumber: 0,
                    clickCount: 1,
                    pressure: 1
                )
            else { continue }
            window.sendEvent(event)
        }
    }

    /// Drags from `point` of `window` by `offset`, right and down positive, and lets go, as a mouse does on
    /// an edge that resizes something.
    ///
    /// The press goes to the view the window finds at `point`, straight to it: a left press through the window
    /// of an app that is not active would only bring the window forward.
    ///
    /// - Throws: ``ScenarioCheckFailure`` when nothing in the window is at `point`.
    func drag(at point: NSPoint, by offset: NSSize, in window: NSWindow) throws(ScenarioCheckFailure) {
        let view = try viewAt(point, in: window)
        let end = NSPoint(x: point.x + offset.width, y: point.y - offset.height)
        view.mouseDown(with: try mouseEvent(.leftMouseDown, at: point, in: window))
        view.mouseDragged(with: try mouseEvent(.leftMouseDragged, at: end, in: window))
        view.mouseUp(with: try mouseEvent(.leftMouseUp, at: end, in: window))
    }

    /// Drags from `point` of `window` to `end` and lets go, delivered as ``drag(at:by:in:)`` delivers its press.
    ///
    /// - Throws: ``ScenarioCheckFailure`` when nothing in the window is at `point`.
    func drag(at point: NSPoint, to end: NSPoint, in window: NSWindow) throws(ScenarioCheckFailure) {
        try drag(at: point, by: NSSize(width: end.x - point.x, height: point.y - end.y), in: window)
    }

    /// Presses `point` of `window` and moves to `end` with the button still down, as a drag does before it lets go.
    ///
    /// ``release(_:at:in:)`` ends it. Delivered as ``drag(at:by:in:)`` delivers its press.
    ///
    /// - Returns: The view that took the press, which takes the rest of the drag.
    /// - Throws: ``ScenarioCheckFailure`` when nothing in the window is at `point`.
    func hold(at point: NSPoint, movingTo end: NSPoint, in window: NSWindow) throws(ScenarioCheckFailure) -> NSView {
        let view = try viewAt(point, in: window)
        view.mouseDown(with: try mouseEvent(.leftMouseDown, at: point, in: window))
        view.mouseDragged(with: try mouseEvent(.leftMouseDragged, at: end, in: window))
        return view
    }

    /// Moves on to `point` with the button still down, in a drag ``hold(at:movingTo:in:)`` began in `view`.
    ///
    /// - Throws: ``ScenarioCheckFailure`` when the event can't be made.
    func move(_ view: NSView, to point: NSPoint, in window: NSWindow) throws(ScenarioCheckFailure) {
        view.mouseDragged(with: try mouseEvent(.leftMouseDragged, at: point, in: window))
    }

    /// Lets go at `point` of a drag ``hold(at:movingTo:in:)`` began in `view`.
    ///
    /// - Throws: ``ScenarioCheckFailure`` when the event can't be made.
    func release(_ view: NSView, at point: NSPoint, in window: NSWindow) throws(ScenarioCheckFailure) {
        view.mouseUp(with: try mouseEvent(.leftMouseUp, at: point, in: window))
    }

    /// Right-clicks `point` of `window`, delivered as ``drag(at:by:in:)`` delivers its press: a row drawn by its
    /// list has no view of its own for ``rightClick(_:)``.
    ///
    /// - Throws: ``ScenarioCheckFailure`` when nothing in the window is at `point`.
    func rightClick(at point: NSPoint, in window: NSWindow) throws(ScenarioCheckFailure) {
        let view = try viewAt(point, in: window)
        view.rightMouseDown(with: try mouseEvent(.rightMouseDown, at: point, in: window))
        view.rightMouseUp(with: try mouseEvent(.rightMouseUp, at: point, in: window))
    }

    /// Double-clicks `point` of `window`, delivered as ``drag(at:by:in:)`` delivers its press.
    ///
    /// - Throws: ``ScenarioCheckFailure`` when nothing in the window is at `point`.
    func doubleClick(at point: NSPoint, in window: NSWindow) throws(ScenarioCheckFailure) {
        let view = try viewAt(point, in: window)
        view.mouseDown(with: try mouseEvent(.leftMouseDown, at: point, in: window, clicks: 1))
        view.mouseUp(with: try mouseEvent(.leftMouseUp, at: point, in: window, clicks: 1))
        view.mouseDown(with: try mouseEvent(.leftMouseDown, at: point, in: window, clicks: 2))
        view.mouseUp(with: try mouseEvent(.leftMouseUp, at: point, in: window, clicks: 2))
    }

    /// Clicks `point` of `window` with `modifiers` held, as ⌘-click, delivered as ``drag(at:by:in:)``
    /// delivers its press.
    ///
    /// - Throws: ``ScenarioCheckFailure`` when nothing in the window is at `point`.
    func click(
        at point: NSPoint,
        modifiers: NSEvent.ModifierFlags = [],
        in window: NSWindow
    ) throws(ScenarioCheckFailure) {
        let view = try viewAt(point, in: window)
        view.mouseDown(with: try mouseEvent(.leftMouseDown, at: point, in: window, modifiers: modifiers))
        view.mouseUp(with: try mouseEvent(.leftMouseUp, at: point, in: window, modifiers: modifiers))
    }

    /// Clicks `point` of `window` on a view that follows its own press until the mouse is up, such as a tab that can
    /// be dragged: the release waits in the app's event queue, as the mouse's does.
    ///
    /// - Throws: ``ScenarioCheckFailure`` when nothing in the window is at `point`.
    func clickTracked(at point: NSPoint, in window: NSWindow) throws(ScenarioCheckFailure) {
        let view = try viewAt(point, in: window)
        NSApp.postEvent(try mouseEvent(.leftMouseUp, at: point, in: window), atStart: false)
        view.mouseDown(with: try mouseEvent(.leftMouseDown, at: point, in: window))
    }

    /// Double-clicks `point` of `window` on a view that follows its own press, as ``clickTracked(at:in:)`` clicks one:
    /// each press goes to the view there then, as the first may remake the tabs.
    ///
    /// - Throws: ``ScenarioCheckFailure`` when nothing in the window is at `point`.
    func doubleClickTracked(at point: NSPoint, in window: NSWindow) throws(ScenarioCheckFailure) {
        for clicks in 1...2 {
            window.contentView?.layoutSubtreeIfNeeded()
            let view = try viewAt(point, in: window)
            NSApp.postEvent(try mouseEvent(.leftMouseUp, at: point, in: window, clicks: clicks), atStart: false)
            view.mouseDown(with: try mouseEvent(.leftMouseDown, at: point, in: window, clicks: clicks))
        }
    }

    /// Drags `view` from `point` of `window` to `end` and lets go, for a view that follows its press in a loop of its
    /// own until the release, as a pane's header does: the moves wait in the app's event queue, `held` runs over `end`
    /// with the button still down, inside that loop, and the release follows it.
    ///
    /// - Throws: ``ScenarioCheckFailure`` when the events can't be made.
    func dragTracked(
        _ view: NSView,
        from point: NSPoint,
        to end: NSPoint,
        in window: NSWindow,
        held: @escaping @MainActor () -> Void
    ) throws(ScenarioCheckFailure) {
        let middle = NSPoint(x: (point.x + end.x) / 2, y: (point.y + end.y) / 2)
        NSApp.postEvent(try mouseEvent(.leftMouseDragged, at: middle, in: window), atStart: false)
        NSApp.postEvent(try mouseEvent(.leftMouseDragged, at: end, in: window), atStart: false)
        let number = window.windowNumber
        // The loop waits for the next event in the event-tracking mode: a timer of that mode fires while it holds.
        let letGo = Timer(timeInterval: 0.3, repeats: false) { _ in
            MainActor.assumeIsolated {
                held()
                let release = NSEvent.mouseEvent(
                    with: .leftMouseUp,
                    location: end,
                    modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: number,
                    context: nil,
                    eventNumber: 0,
                    clickCount: 1,
                    pressure: 1
                )
                if let release { NSApp.postEvent(release, atStart: false) }
            }
        }
        RunLoop.main.add(letGo, forMode: .eventTracking)
        view.mouseDown(with: try mouseEvent(.leftMouseDown, at: point, in: window))
        // A press that never became a drag ends before the timer; its release must not come later.
        letGo.invalidate()
    }

    /// Clicks `point` of a text view in `window`, as the mouse does in a key window: the view under the point takes
    /// the keyboard, and its own tracking of the press reads the release from the app's event queue.
    ///
    /// - Throws: ``ScenarioCheckFailure`` when nothing in the window is at `point`.
    func clickText(at point: NSPoint, in window: NSWindow) throws(ScenarioCheckFailure) {
        let view = try viewAt(point, in: window)
        window.makeFirstResponder(view)
        NSApp.postEvent(try mouseEvent(.leftMouseUp, at: point, in: window), atStart: false)
        view.mouseDown(with: try mouseEvent(.leftMouseDown, at: point, in: window))
    }

    /// Clicks `point` of `window` with the left or the right button through the app's event queue, as the mouse does:
    /// the window finds the view under the point while the click is the current event, and SwiftUI sees it as its own.
    ///
    /// For a click that must land on what lies on top, such as a menu over rows with AppKit views of their own:
    /// ``press(_:)`` and ``showMenu(of:)`` reach their element without hit-testing. The click comes after the step's
    /// action, `expect` waits for what it does. An AppKit view that doesn't take the first mouse gets nothing: the
    /// window isn't key.
    ///
    /// - Throws: ``ScenarioCheckFailure`` when the event can't be made.
    func postClick(at point: NSPoint, right: Bool = false, in window: NSWindow) throws(ScenarioCheckFailure) {
        let types: [NSEvent.EventType] = right ? [.rightMouseDown, .rightMouseUp] : [.leftMouseDown, .leftMouseUp]
        for type in types {
            let event = try mouseEvent(type, at: point, in: window)
            guard right else {
                NSApp.postEvent(event, atStart: false)
                continue
            }
            // The event says button 0 for either button, and SwiftUI takes a button 0 up for a left click.
            guard let copy = event.cgEvent?.copy() else {
                throw ScenarioCheckFailure(expected: "a \(type) event", actual: "none")
            }
            copy.setIntegerValueField(.mouseEventButtonNumber, value: Int64(CGMouseButton.right.rawValue))
            guard let rightEvent = NSEvent(cgEvent: copy) else {
                throw ScenarioCheckFailure(expected: "a \(type) event", actual: "none")
            }
            NSApp.postEvent(rightEvent, atStart: false)
        }
    }

    /// Moves the mouse to `point` of `window` with `modifiers` held, as ⌘ over a name, delivered as
    /// ``drag(at:by:in:)`` delivers its press.
    ///
    /// - Throws: ``ScenarioCheckFailure`` when nothing in the window is at `point`.
    func hover(
        at point: NSPoint,
        modifiers: NSEvent.ModifierFlags = [],
        in window: NSWindow
    ) throws(ScenarioCheckFailure) {
        let event = try mouseEvent(.mouseMoved, at: point, in: window, modifiers: modifiers)
        try viewAt(point, in: window).mouseMoved(with: event)
    }

    /// Brings the mouse into the view at `point` of `window`, which a tracking area reports.
    ///
    /// - Throws: ``ScenarioCheckFailure`` when nothing in the window is at `point`.
    func enter(at point: NSPoint, in window: NSWindow) throws(ScenarioCheckFailure) {
        try viewAt(point, in: window).mouseEntered(with: try mouseEvent(.mouseMoved, at: point, in: window))
    }

    /// Brings the mouse onto `view` (`true`) or takes it off (`false`), as its own tracking area reports, whatever
    /// lies over it, as an AppKit view under a SwiftUI control.
    ///
    /// - Throws: ``ScenarioCheckFailure`` when `view` is in no window.
    func hover(_ view: NSView, entering: Bool) throws(ScenarioCheckFailure) {
        guard let window = view.window else {
            throw ScenarioCheckFailure(expected: "\(Swift.type(of: view)) in a window", actual: "none")
        }
        let frame = view.convert(view.bounds, to: nil)
        let event = try mouseEvent(.mouseMoved, at: NSPoint(x: frame.midX, y: frame.midY), in: window)
        if entering { view.mouseEntered(with: event) } else { view.mouseExited(with: event) }
    }

    /// Scrolls whatever scrolls at `point` of `window` by `delta`, right and down positive, as a mouse
    /// wheel does, delivered as ``drag(at:by:in:)`` delivers its press; the event's location is `point`.
    ///
    /// - Throws: ``ScenarioCheckFailure`` when nothing in the window is at `point`.
    func scroll(at point: NSPoint, by delta: NSSize, in window: NSWindow) throws(ScenarioCheckFailure) {
        let view = try viewAt(point, in: window)
        // A wheel turned away from the user moves the content down: deltas are the other way round.
        guard
            let wheel = CGEvent(
                scrollWheelEvent2Source: nil,
                units: .pixel,
                wheelCount: 2,
                wheel1: Int32(-delta.height),
                wheel2: Int32(-delta.width),
                wheel3: 0
            )
        else { throw ScenarioCheckFailure(expected: "a scroll wheel event", actual: "none") }
        // An event without a window carries its location in screen points, which a view reads as the
        // window's: the location is `point` itself, in the flipped coordinates of Core Graphics.
        wheel.location = CGPoint(x: point.x, y: (NSScreen.screens.first?.frame.height ?? 0) - point.y)
        guard let event = NSEvent(cgEvent: wheel), event.locationInWindow == point else {
            throw ScenarioCheckFailure(expected: "a scroll wheel event at \(NSStringFromPoint(point))", actual: "none")
        }
        view.scrollWheel(with: event)
    }

    /// Scrolls by `pixels`, down positive, over `point` of `window` with two fingers on a trackpad: one step of a
    /// gesture in `phase`, through the window's own handling of the event, which finds what scrolls under the point.
    ///
    /// - Throws: ``ScenarioCheckFailure`` when the event can't be made.
    func sendScroll(
        at point: NSPoint,
        by pixels: Int32,
        phase: CGScrollPhase,
        in window: NSWindow
    ) throws(ScenarioCheckFailure) {
        // A wheel turned away from the user moves the content down: deltas are the other way round.
        guard
            let wheel = CGEvent(
                scrollWheelEvent2Source: nil,
                units: .pixel,
                wheelCount: 1,
                wheel1: -pixels,
                wheel2: 0,
                wheel3: 0
            )
        else { throw ScenarioCheckFailure(expected: "a scroll wheel event", actual: "none") }
        // An event without a window carries its location in screen points, which the window reads as its own.
        wheel.location = CGPoint(x: point.x, y: (NSScreen.screens.first?.frame.height ?? 0) - point.y)
        wheel.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        wheel.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue))
        guard let event = NSEvent(cgEvent: wheel), event.locationInWindow == point else {
            throw ScenarioCheckFailure(expected: "a scroll wheel event at \(NSStringFromPoint(point))", actual: "none")
        }
        window.sendEvent(event)
    }

    /// The view `window` finds at `point`, in window coordinates, as it does for a click.
    func viewAt(_ point: NSPoint, in window: NSWindow) throws(ScenarioCheckFailure) -> NSView {
        guard let content = window.contentView, let frame = content.superview,
            let view = content.hitTest(frame.convert(point, from: nil))
        else {
            throw ScenarioCheckFailure(expected: "a view at \(NSStringFromPoint(point))", actual: "none")
        }
        return view
    }

    private func mouseEvent(
        _ type: NSEvent.EventType,
        at location: NSPoint,
        in window: NSWindow,
        clicks: Int = 1,
        modifiers: NSEvent.ModifierFlags = []
    ) throws(ScenarioCheckFailure) -> NSEvent {
        guard
            let event = NSEvent.mouseEvent(
                with: type,
                location: location,
                modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: clicks,
                pressure: 1
            )
        else { throw ScenarioCheckFailure(expected: "a \(type) event", actual: "none") }
        return event
    }

    /// Presses a button or a menu item as VoiceOver does.
    ///
    /// A left click through the window would do the same while the app is active; while it is not, AppKit
    /// spends the first click on bringing the window forward, and the press never reaches the view.
    ///
    /// - Throws: ``ScenarioCheckFailure`` when the view is not shown whole, after scrolling to it
    ///   (``UIProbe/revealWhole(_:_:)``), or is disabled or cannot be pressed.
    func press(_ view: NSView) throws(ScenarioCheckFailure) {
        try UIProbe.revealWhole(view, UIProbe.name(of: view))
        guard view.accessibilityPerformPress() else {
            let name = view.accessibilityLabel() ?? String(describing: Swift.type(of: view))
            throw ScenarioCheckFailure(expected: "“\(name)” pressed", actual: "disabled or not pressable")
        }
    }

    /// Puts the keyboard in a text field or editor as VoiceOver does, by focusing it.
    ///
    /// A click would do the same while the app is active; a press sent straight to a text view waits in its
    /// own loop for a mouse-up that never comes.
    ///
    /// - Throws: ``ScenarioCheckFailure`` when the view is not shown whole, after scrolling to it.
    func focus(_ view: NSView) throws(ScenarioCheckFailure) {
        try UIProbe.revealWhole(view, UIProbe.name(of: view))
        view.setAccessibilityFocused(true)
    }
}

/// A key with its modifiers, compared as a menu compares its key equivalents: `N` with ⌘ is ⇧⌘N.
struct KeyShortcut: Equatable, CustomStringConvertible {
    let key: String
    let modifiers: NSEvent.ModifierFlags

    init(key: String, modifiers: NSEvent.ModifierFlags) {
        var held = modifiers.intersection([.command, .option, .control, .shift])
        let lower = key.lowercased()
        if lower != key { held.insert(.shift) }
        self.key = lower
        self.modifiers = held
    }

    static func == (lhs: KeyShortcut, rhs: KeyShortcut) -> Bool {
        lhs.key == rhs.key && lhs.modifiers.rawValue == rhs.modifiers.rawValue
    }

    var description: String {
        let symbols: [(NSEvent.ModifierFlags, String)] = [
            (.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘"),
        ]
        return symbols.filter { modifiers.contains($0.0) }.map(\.1).joined() + key.uppercased()
    }
}

/// The characters AppKit gives the arrow keys, for ``UserInput/pressInFocus(_:_:in:)``.
enum Arrow {
    static let up = Character(UnicodeScalar(NSUpArrowFunctionKey) ?? " ")
    static let down = Character(UnicodeScalar(NSDownArrowFunctionKey) ?? " ")
    static let left = Character(UnicodeScalar(NSLeftArrowFunctionKey) ?? " ")
    static let right = Character(UnicodeScalar(NSRightArrowFunctionKey) ?? " ")
}

/// Characters of the page keys, as the keyboard sends them.
enum FunctionKey {
    static let pageDown = Character(UnicodeScalar(NSPageDownFunctionKey) ?? " ")
}

/// Virtual key codes of the US layout: libghostty encodes a key by its code as well as its text.
private enum KeyCodes {
    private static let codes: [Character: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12,
        "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23,
        "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34,
        "p": 35, "\r": 36, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45,
        "m": 46, ".": 47, "\t": 48, " ": 49, "`": 50, "\u{7f}": 51, "\u{1b}": 53,
        Arrow.left: 123, Arrow.right: 124, Arrow.down: 125, Arrow.up: 126,
        FunctionKey.pageDown: 121,
    ]

    /// Characters typed with ⇧, by the character of the same key without it.
    private static let shifted: [Character: Character] = [
        "!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6", "&": "7", "*": "8", "(": "9", ")": "0",
        "_": "-", "+": "=", "{": "[", "}": "]", "|": "\\", ":": ";", "\"": "'", "<": ",", ">": ".", "?": "/",
        "~": "`",
    ]

    static func code(for characters: String) -> UInt16 {
        guard let first = characters.first else { return 0 }
        return codes[shifted[first] ?? Character(first.lowercased())] ?? 0
    }

    /// True for an uppercase letter or a symbol typed with ⇧.
    static func isShifted(_ characters: String) -> Bool {
        guard let first = characters.first else { return false }
        return shifted[first] != nil || (first.isLetter && first.isUppercase)
    }
}

/// A key press posted to the app's event queue: taken once a marker posted right after it arrives.
///
/// The queue hands events on in order, and a key monitor would not see the press when an earlier monitor (a shortcut
/// recorder) takes it.
@MainActor
final class PostedKey {
    private(set) var isTaken = false
    private var monitor: Any?
    private static let markerSubtype: Int16 = 0x4450

    fileprivate func follow(in window: NSWindow) {
        let id = Int.random(in: 1...Int.max)
        let subtype = Self.markerSubtype
        monitor = NSEvent.addLocalMonitorForEvents(matching: .applicationDefined) { [weak self] event in
            guard event.subtype.rawValue == subtype, event.data1 == id else { return event }
            self?.isTaken = true
            return nil
        }
        let marker = NSEvent.otherEvent(
            with: .applicationDefined,
            location: .zero,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            subtype: subtype,
            data1: id,
            data2: 0
        )
        if let marker { NSApp.postEvent(marker, atStart: false) }
    }

    isolated deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }
}
#endif
