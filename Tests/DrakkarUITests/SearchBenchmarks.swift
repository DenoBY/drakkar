import AppKit
import DrakkarCore
import DrakkarState
import Foundation
import Testing

@testable import DrakkarUI

/// Times the main-actor work behind search fields of the UI.
///
/// Run with `DRAKKAR_BENCH=1 swift test --filter UISearchBenchmarks`.
@MainActor
@Suite("UI search benchmarks", .enabled(if: ProcessInfo.processInfo.environment["DRAKKAR_BENCH"] != nil))
struct UISearchBenchmarks {
    @Test("Find in files colours 2000 hits")
    func findHits() {
        let lines = (0..<2000).map { "        $order->total = $this->pricing->total($order, $coupon\($0)); // order" }
        Self.measure("Find in files colours 2000 hit lines", steps: 5) {
            for line in lines {
                _ = HitText.attributed(
                    line,
                    match: NSRange(location: 9, length: 5),
                    current: false,
                    language: SyntaxLanguage.forPath("app/Order.php"),
                    trimLeading: true
                )
            }
        }
    }

    @Test("The branch menu filters 600 branches")
    func branchMenu() throws {
        var entries: [MenuEntry] = []
        for group in ["Local", "Remote"] {
            var header = MenuItem(group)
            header.isGroup = true
            header.isCollapsible = true
            header.isCollapsed = true
            entries.append(.item(header))
            for index in 0..<300 {
                var item = MenuItem("feature/order-\(index)-coupon")
                item.indent = 16
                item.monoTitle = true
                item.note = index % 5 == 0 ? "origin/feature/order-\(index)" : nil
                entries.append(.item(item))
            }
        }
        let menu = PopupMenu(entries, width: 320, searchPlaceholder: "Search branches")
        let field = try #require(menu.subviews.compactMap { $0 as? NSTextField }.first)
        var step = 0
        let queries = ["o", "or", "ord", "orde", "order", "order-", "order-1", "order-", "order", "o"]
        Self.measure("Branch menu keystroke, 600 branches", steps: 30) {
            field.stringValue = queries[step % queries.count]
            step += 1
            menu.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
            menu.layoutSubtreeIfNeeded()
        }
    }

    static func measure(_ label: String, steps: Int, _ step: () -> Void) {
        let clock = ContinuousClock()
        var times: [Duration] = []
        for _ in 0..<steps {
            times.append(clock.measure(step))
        }
        times.sort()
        let total = times.reduce(Duration.zero, +)
        print("BENCH \(label): mean \(total / steps), worst \(times[steps - 1])")
    }
}
