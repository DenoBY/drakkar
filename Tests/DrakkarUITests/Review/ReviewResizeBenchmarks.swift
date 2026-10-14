import AppKit
import DrakkarCore
import DrakkarState
import Foundation
import QuartzCore
import Testing

@testable import DrakkarUI

/// Times one step of a drag of Review's CHANGED FILES edge: layout and drawing of each side.
///
/// Run with `DRAKKAR_BENCH=1 swift test --filter ReviewResizeBenchmarks`.
@MainActor
@Suite("Review resize benchmarks", .enabled(if: ProcessInfo.processInfo.environment["DRAKKAR_BENCH"] != nil))
struct ReviewResizeBenchmarks {
    @Test("CHANGED FILES with sixty files, one width step")
    func fileList() {
        let list = ReviewFileList()
        let host = Self.window(with: list, size: NSSize(width: 240, height: 900))
        let files = laravelChanges()
        list.show(files, tracked: files.count, selected: files[3].path, notes: [:], unversionedOpen: false)
        Self.settle(host)
        Self.measure("CHANGED FILES width step", steps: 200) { index in
            list.frame.size.width = 240 + CGFloat(index)
            Self.settle(host)
        }
    }

    @Test("A 4000-line diff in Whole file, one width step")
    func diff() {
        let diff = DiffView()
        let host = Self.window(with: diff, size: NSSize(width: 1000, height: 900))
        diff.mode = .wholeFile
        diff.document = Self.longDocument()
        Self.settle(host)
        Self.measure("diff width step", steps: 200) { index in
            diff.frame.size.width = 1000 - CGFloat(index)
            Self.settle(host)
        }
    }

    private static func window(with view: NSView, size: NSSize) -> NSWindow {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = view
        view.wantsLayer = true
        view.frame = NSRect(origin: .zero, size: size)
        window.orderBack(nil)
        return window
    }

    /// Lays out and draws what changed; layer-backed views draw when the transaction commits.
    private static func settle(_ window: NSWindow) {
        window.layoutIfNeeded()
        window.displayIfNeeded()
        CATransaction.flush()
    }

    private static func longDocument() -> DiffDocument {
        let count = 4000
        var newLines = (1...count).map { "        $this->value\($0) = $request->input('field_\($0)', null);" }
        var diff = "diff --git a/app/Big.php b/app/Big.php\n--- a/app/Big.php\n+++ b/app/Big.php\n"
        for hunk in stride(from: 10, to: count - 10, by: 40) {
            diff += "@@ -\(hunk),4 +\(hunk),4 @@ class Big\n"
            diff += " \(newLines[hunk - 1])\n"
            diff += "-        $old = \(hunk);\n"
            newLines[hunk] = "        $new = \(hunk) + 1;"
            diff += "+\(newLines[hunk])\n"
            diff += " \(newLines[hunk + 1])\n"
            diff += " \(newLines[hunk + 2])\n"
        }
        return DiffDocument(diff: GitParser.unifiedDiff(diff)[0], newFileLines: newLines)
    }

    private static func measure(_ label: String, steps: Int, _ step: (Int) -> Void) {
        let clock = ContinuousClock()
        var times: [Duration] = []
        for index in 0..<steps {
            times.append(clock.measure { step(index) })
        }
        times.sort()
        let total = times.reduce(Duration.zero, +)
        print("BENCH \(label): mean \(total / steps), p95 \(times[steps * 95 / 100]), worst \(times[steps - 1])")
    }
}
