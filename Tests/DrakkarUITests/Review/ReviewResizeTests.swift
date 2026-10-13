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

/// The row views of CHANGED FILES, top to bottom.
@MainActor
func treeRows(of list: ReviewFileList) -> [NSView] {
    let scroll = list.subviews.compactMap { $0 as? NSScrollView }.first
    return scroll?.documentView?.subviews ?? []
}

@MainActor
@Suite("Review resizing")
struct ReviewResizeTests {
    @Test("A wider CHANGED FILES keeps its rows and widens them in place")
    func fileListResizesRowsInPlace() {
        let list = ReviewFileList()
        list.frame = NSRect(x: 0, y: 0, width: 240, height: 800)
        list.show(laravelChanges(), selected: nil, notes: [:])
        list.layoutSubtreeIfNeeded()
        let before = treeRows(of: list).map(ObjectIdentifier.init)
        #expect(before.count > 60)
        list.frame.size.width = 400
        list.layoutSubtreeIfNeeded()
        let rows = treeRows(of: list)
        #expect(rows.map(ObjectIdentifier.init) == before)
        let inner = 400 - ReviewMetrics.filesPadding * 2
        #expect(rows.allSatisfy { $0.frame.width == inner })
    }
}
