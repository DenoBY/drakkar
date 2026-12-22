import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import Foundation
import Testing

@testable import DrakkarUI

/// Times the main-actor work behind search fields of the UI.
///
/// Run with `DRAKKAR_BENCH=1 swift test --no-parallel --filter UISearchBenchmarks`.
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
            header.titleLook.isGroup = true
            header.nesting.isCollapsible = true
            header.nesting.isCollapsed = true
            entries.append(.item(header))
            for index in 0..<300 {
                var item = MenuItem("feature/order-\(index)-coupon")
                item.nesting.indent = 16
                item.titleLook.isMono = true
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

    @Test("Find in a session of 400 prompts")
    func transcriptFind() {
        let output = (1...60).map { "PHPUnit 10.5 \($0): tests/Feature/OrderTest.php::test_total_\($0) passed" }
            .joined(separator: "\n")
        var items: [TranscriptItem] = []
        for index in 0..<400 {
            items.append(.prompt(text: "Fix the coupon total for order \(index)", date: nil))
            items.append(
                .toolCall(
                    ToolCall(id: "\(index)", name: "Bash", argument: "phpunit", output: output, state: .succeeded)
                )
            )
            items.append(.answer(markdown: "The total now rounds once.\n\n```php\n$total = round($sum, 2);\n```"))
        }
        let document = TranscriptDocument(builder: TranscriptBlockBuilder())
        document.geometry = TranscriptStyle().geometry(width: 900)
        document.update(items)
        var step = 0
        let queries = ["o", "or", "ord", "orde", "order", "order 3", "order 39"]
        Self.measure("Session find per key, all lines, 400 prompts", steps: 14) {
            document.search(queries[step % queries.count])
            step += 1
        }
        Self.measure("Session find per key, main-actor part, 400 prompts", steps: 14) {
            _ = document.searchLines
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
