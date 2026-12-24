import AppKit
import DrakkarModel
import Foundation
import Testing

@testable import DrakkarUI

@MainActor
@Suite("A row of tabs")
struct TabStripRowTests {
    private let window = OffscreenWindow(size: NSSize(width: 900, height: 200))

    private func makeOwner(_ tabs: [TabFace], active: Int, width: CGFloat, isTitleBar: Bool = false) -> Owner {
        let owner = Owner(
            row: TabStripRow(takesFirstClick: isTitleBar, narrowsTabs: isTitleBar),
            tabs: tabs,
            activeID: tabs[active].id
        )
        owner.row.frame = NSRect(x: 0, y: 0, width: width, height: 35)
        window.contentView?.addSubview(owner.row)
        owner.show()
        owner.row.layoutSubtreeIfNeeded()
        return owner
    }

    private func tab(_ name: String, note: String? = nil) -> TabFace {
        var face = TabFace(id: UUID(), mark: .agent(.claude), name: name)
        face.dot = .working
        face.note = note.map { TabFace.Note(text: $0) }
        return face
    }

    @Test("In a small window the active tab is whole with its ×, and + stays in the room", arguments: [1, 5])
    func narrowRoom(count: Int) throws {
        let tabs = (0..<count).map { tab("Compare the JSON parsers by speed \($0)", note: "· hardbox-1") }
        let owner = makeOwner(tabs, active: count - 1, width: 240, isTitleBar: true)
        let row = owner.row
        let active = try #require(row.button(of: tabs[count - 1].id))
        #expect(active.fittingWidth > 240)
        #expect(active.frame.minX >= row.scroller.bounds.minX - 0.5)
        #expect(active.frame.maxX <= row.scroller.bounds.maxX + 0.5)
        #expect(row.newButton.frame.maxX <= 240)
        #expect(row.overflowButton.isHidden == (count == 1))
    }

    @Test("A dropped tab goes to the place it was dragged to, within its reach; let go as on Esc it goes back")
    func drag() {
        let owner = makeOwner(["a", "b", "c"].map { tab($0) }, active: 0, width: 800)
        let ids = owner.tabs.map(\.id)
        owner.row.previewDrag(of: ids[0], by: 600)
        owner.row.endPreviewedDrag(dropping: false)
        #expect(owner.tabs.map(\.id) == ids)
        owner.row.previewDrag(of: ids[0], by: 600)
        owner.row.endPreviewedDrag(dropping: true)
        #expect(owner.tabs.map(\.id) == [ids[1], ids[2], ids[0]])
        #expect(owner.row.buttons.map(\.frame.minX) == owner.row.buttons.map(\.frame.minX).sorted())
        owner.tabs[0].reach = .places(0...1)
        owner.show()
        owner.row.previewDrag(of: ids[1], by: 600)
        owner.row.endPreviewedDrag(dropping: true)
        #expect(owner.tabs.map(\.id) == [ids[2], ids[1], ids[0]])
    }

    @Test("A status that changes while a tab is renamed keeps what was typed, and the row says it is renamed")
    func renameSurvives() async throws {
        let owner = makeOwner([tab("a"), tab("b")], active: 0, width: 800)
        #expect(!owner.row.isRenaming)
        owner.tabs[0].renamePlaceholder = "New session"
        owner.show()
        // The field takes the keyboard on the next turn of the main queue.
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        let field = try #require(textField(in: owner.row))
        #expect(field.currentEditor() != nil)
        field.currentEditor()?.string = "typed"
        owner.tabs[1].dot = .idle
        owner.show()
        #expect(owner.row.isRenaming)
        #expect(owner.row.button(of: owner.tabs[0].id)?.renameDraft?.text == "typed")
        owner.tabs[0].renamePlaceholder = nil
        owner.show()
        #expect(!owner.row.isRenaming)
    }

    @Test("Only a row that takes the first click acts while another window has the keyboard", arguments: [true, false])
    func firstClick(isTitleBar: Bool) {
        let row = makeOwner([tab("a")], active: 0, width: 800, isTitleBar: isTitleBar).row
        let pressed: [NSView] = [row.buttons[0], row.newButton, row.overflowButton]
        #expect(pressed.map { $0.acceptsFirstMouse(for: nil) } == [isTitleBar, isTitleBar, isTitleBar])
    }

    @Test("A click past + goes to the view behind")
    func freeSpace() {
        let row = makeOwner([tab("a")], active: 0, width: 800).row
        #expect(row.hitTest(NSPoint(x: 790, y: 17)) == nil)
        #expect(row.hitTest(NSPoint(x: 5, y: 17)) === row.buttons[0])
    }

    private func textField(in view: NSView) -> NSTextField? {
        func subtree(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(subtree) }
        return subtree(view).compactMap { $0 as? NSTextField }.first(where: \.isEditable)
    }
}

@MainActor
private final class Owner: TabStripRowDelegate {
    let row: TabStripRow
    var tabs: [TabFace]
    let activeID: UUID

    init(row: TabStripRow, tabs: [TabFace], activeID: UUID) {
        self.row = row
        self.tabs = tabs
        self.activeID = activeID
        row.delegate = self
    }

    func show() {
        row.show(tabs, activeID: activeID)
    }

    func tabStripRow(_ row: TabStripRow, perform action: TabStripAction) {
        guard case .tab(let id, .move(let index)) = action, let from = tabs.firstIndex(where: { $0.id == id })
        else { return }
        tabs.insert(tabs.remove(at: from), at: index)
        show()
    }
}
