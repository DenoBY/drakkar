import AppKit
import DrakkarCore
import DrakkarUI
import Testing

@Test("SVG paths with lines, curves and arcs fill the expected box on the 24-point grid")
func svgBounds() {
    let box = SVGPath.path("M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z")
        .boundingBoxOfPath
    #expect(abs(box.minX - 3) < 0.01 && abs(box.maxX - 21) < 0.01)
    #expect(abs(box.minY - 5) < 0.01 && abs(box.maxY - 19) < 0.01)
    let circle = SVGPath.path("M18 11a7 7 0 1 1-14 0 7 7 0 0 1 14 0z").boundingBoxOfPath
    #expect(abs(circle.width - 14) < 0.1 && abs(circle.height - 14) < 0.1)
}

@Test("Arc flags written without separators parse, as the boards write them")
func svgCompactFlags() {
    let box = SVGPath.path("M21 6a3 3 0 1 1-6 0 3 3 0 0 1 6 0").boundingBoxOfPath
    #expect(abs(box.width - 6) < 0.1 && abs(box.height - 6) < 0.1)
}

@Test("Every icon parses to a path inside the 24-point grid")
func iconsParse() {
    for icon in Icon.allCases {
        let box = icon.path.boundingBoxOfPath
        #expect(!box.isEmpty || box.width > 0 || box.height > 0, "\(icon)")
        #expect(box.minX >= 0 && box.maxX <= 24 && box.minY >= 0 && box.maxY <= 24, "\(icon)")
    }
}

@Test("Statuses map to the dots of the design: red errors, yellow needs you, ring for idle")
func statusDots() {
    #expect(AgentStatus.working.dotStyle == .working)
    #expect(AgentStatus.needsYou.dotStyle == .waiting)
    #expect(AgentStatus.done.dotStyle == .done)
    #expect(AgentStatus.exited(code: 1).dotStyle == .error)
    #expect(AgentStatus.notFound.dotStyle == .error)
    #expect(AgentStatus.idle.dotStyle == .idle)
    #expect(AgentStatus.stopped.dotStyle == .idle)
}

@Test("A dialog over a dialog keeps one scrim, on the topmost; closing it moves the scrim back")
func oneScrim() {
    let host = OverlayHost(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
    let first = NSView()
    let second = NSView()
    // Catchers are the views the host adds under each dialog; the dimmed ones have a colour.
    func dimmed() -> [Int] {
        host.subviews.indices.filter { index in
            let view = host.subviews[index]
            guard view !== first, view !== second else { return false }
            view.updateLayer()
            return (view.layer?.backgroundColor?.alpha ?? 0) > 0
        }
    }
    host.present(first, scrim: true, dismissOnOutsideClick: nil)
    #expect(dimmed() == [0])
    host.present(second, scrim: true, dismissOnOutsideClick: nil)
    #expect(dimmed() == [2])
    host.dismiss(second)
    #expect(dimmed() == [0])
}

@MainActor
@Test("A menu search shows the matching rows in their groups and reuses the rows made for an earlier key")
func menuSearchReusesRows() throws {
    var group = MenuItem("Local")
    group.isCollapsible = true
    group.isCollapsed = true
    var entries: [MenuEntry] = [.item(group)]
    for name in ["feature/bots", "feature/billing", "fix/login"] {
        var item = MenuItem(name)
        item.indent = 16
        entries.append(.item(item))
    }
    let menu = PopupMenu(entries, width: 320, searchPlaceholder: "Search branches")
    let field = try #require(menu.subviews.compactMap { $0 as? NSTextField }.first)
    let list = try #require(menu.subviews.compactMap { $0 as? NSScrollView }.first?.documentView)
    func type(_ text: String) -> [NSView] {
        field.stringValue = text
        menu.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        return list.subviews.filter { !$0.isHidden }.sorted { $0.frame.minY < $1.frame.minY }
    }
    #expect(type("").count == 1)
    let feature = type("feat")
    #expect(feature.count == 3)
    let again = type("fea")
    #expect(again.map(ObjectIdentifier.init) == feature.map(ObjectIdentifier.init))
    #expect(type("login").count == 2)
    #expect(type("").count == 1)
}
