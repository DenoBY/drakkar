import AppKit
import DrakkarCore
import DrakkarState
import Foundation
import Testing

@testable import DrakkarUI

/// Sixty changed files of a Laravel project, in a dozen nested folders.
func laravelChanges() -> [ReviewFile] {
    let folders = [
        "app/Http/Controllers/Api/V1", "app/Http/Controllers/Admin", "app/Models", "app/Services/Billing",
        "app/Services/Orders", "app/Jobs", "database/migrations", "resources/views/admin/orders",
        "routes", "tests/Feature/Api", "tests/Unit/Services", "config",
    ]
    return (0..<60).map { index in
        ReviewFile(
            path: "\(folders[index % folders.count])/SomeLongClassName\(index).php",
            kind: index % 7 == 0 ? .added : .modified,
            additions: index * 3,
            deletions: index
        )
    }
}

/// The tree of CHANGED FILES.
@MainActor
func changedFilesTree(of list: ReviewFileList) -> ChangedFilesTree? {
    list.subviews.compactMap { $0 as? NSScrollView }.first?.documentView as? ChangedFilesTree
}

/// The rows of CHANGED FILES as VoiceOver reads them, top to bottom.
@MainActor
func treeRows(of list: ReviewFileList) -> [NSAccessibilityElement] {
    (changedFilesTree(of: list)?.accessibilityChildren() ?? []).compactMap { $0 as? NSAccessibilityElement }
}

@MainActor
@Suite("Review resizing")
struct ReviewResizeTests {
    @Test("A wider CHANGED FILES keeps its rows and widens them in place")
    func fileListResizesRowsInPlace() {
        let list = ReviewFileList()
        list.frame = NSRect(x: 0, y: 0, width: 240, height: 800)
        list.show(laravelChanges(), tracked: laravelChanges().count, selected: nil, notes: [:], openUnversioned: [])
        list.layoutSubtreeIfNeeded()
        let before = treeRows(of: list).map(ObjectIdentifier.init)
        #expect(before.count > 60)
        list.frame.size.width = 400
        list.layoutSubtreeIfNeeded()
        let rows = treeRows(of: list)
        #expect(rows.map(ObjectIdentifier.init) == before)
        // The rows end at the clip view, inside the sidebar's padding, with the scroller over that padding.
        let inner = 400 - ReviewFileList.rowsLeft - ReviewFileList.rowsRight
        let clip = list.subviews.compactMap { $0 as? NSScrollView }.first?.contentSize.width ?? 0
        #expect(clip > inner / 2 && clip <= inner)
        #expect(rows.allSatisfy { $0.accessibilityFrameInParentSpace().width == clip })
    }

    @Test("Dragging an edge reports every move and ends once; a click without a move does not end a drag")
    func dividerEndsOnce() throws {
        let handle = DividerHandle(.horizontal)
        handle.frame = NSRect(x: 0, y: 0, width: 5, height: 100)
        var offsets: [CGFloat] = []
        var ends = 0
        handle.onDrag = { offsets.append($0) }
        handle.onEnd = { ends += 1 }
        func event(_ type: NSEvent.EventType, x: CGFloat) throws -> NSEvent {
            try #require(
                NSEvent.mouseEvent(
                    with: type,
                    location: NSPoint(x: x, y: 50),
                    modifierFlags: [],
                    timestamp: 0,
                    windowNumber: 0,
                    context: nil,
                    eventNumber: 0,
                    clickCount: 1,
                    pressure: 1
                )
            )
        }
        handle.mouseDown(with: try event(.leftMouseDown, x: 2))
        handle.mouseUp(with: try event(.leftMouseUp, x: 2))
        #expect(ends == 0)
        handle.mouseDown(with: try event(.leftMouseDown, x: 2))
        for x in stride(from: 3, through: 40, by: 1) {
            handle.mouseDragged(with: try event(.leftMouseDragged, x: CGFloat(x)))
        }
        handle.mouseUp(with: try event(.leftMouseUp, x: 40))
        #expect(offsets.count == 38)
        #expect(offsets.last == 38)
        #expect(ends == 1)
    }
}
