import AppKit
import DrakkarModel
import Foundation
import Testing

@testable import DrakkarUI

/// Times the first show of a long transcript and one width step of a window resize.
///
/// Run with `DRAKKAR_BENCH=1 swift test --filter TranscriptBenchmarks`.
@MainActor
@Suite("Transcript benchmarks", .enabled(if: Bench.isOn))
struct TranscriptBenchmarks {
    @Test("A session of 1000 prompts, 5000 items: first show and a width step")
    func longSession() async {
        let items = Self.session(prompts: 1000)
        let view = TranscriptView(projectRoot: URL(filePath: "/Users/dev/shop"))
        let window = Bench.window(with: view, size: NSSize(width: 1000, height: 900))
        Bench.settle(window)
        await Bench.once("Transcript first show, \(items.count) items") {
            view.setItems(items)
            Bench.settle(window)
        }
        #expect(view.promptCount == 1000)
        Bench.measure("Transcript width step, \(items.count) items", steps: 40) { index in
            view.frame.size.width = 1000 - CGFloat(index + 1)
            Bench.settle(window)
        }
        // The same window with a short session: what a width step costs whatever the length.
        let short = Self.session(prompts: 10)
        view.setItems(short)
        Bench.settle(window)
        Bench.measure("Transcript width step, \(short.count) items", steps: 40) { index in
            view.frame.size.width = 1000 - CGFloat(index + 1)
            Bench.settle(window)
        }
        let document = TranscriptDocument(builder: TranscriptBlockBuilder())
        document.geometry = TranscriptStyle().geometry(width: 900)
        document.update(items)
        Bench.measure("Transcript relayout of every block, \(items.count) items", steps: 20) { index in
            document.geometry = TranscriptStyle().geometry(width: 900 - CGFloat(index + 1))
        }
        withExtendedLifetime(window) {}
    }

    /// Prompts with a markdown answer holding code, a test run with long output, an edit and an exploration.
    static func session(prompts: Int) -> [TranscriptItem] {
        let output = (1...40).map { "PHPUnit 10.5 \($0): tests/Feature/OrderTest.php::test_total_\($0) passed" }
            .joined(separator: "\n")
        let diff = """
            diff --git a/app/Order.php b/app/Order.php
            --- a/app/Order.php
            +++ b/app/Order.php
            @@ -10,4 +10,5 @@ class Order
                 public function total(): float
                 {
            -        return $this->sum;
            +        $total = round($this->sum, 2);
            +        return $total - $this->coupon;
                 }
            """
        let hunks = GitParser.unifiedDiff(diff).first?.hunks ?? []
        let answer = """
            The total now rounds **once**, after the coupon, so a coupon that applies twice no longer \
            leaves a cent behind. The tests in `OrderTest` cover both orders of the discounts.

            ```php
            public function total(): float
            {
                $total = round($this->sum, 2);
                return $total - $this->coupon;
            }
            ```

            - `Order::total()` rounds after the discount
            - `CouponTest` checks the double coupon
            """
        var items: [TranscriptItem] = []
        for index in 0..<prompts {
            items.append(.prompt(text: "Fix the coupon total for order \(index); it is a cent off", date: nil))
            items.append(
                .exploration(
                    Exploration(calls: [
                        ToolCall(
                            id: "g\(index)",
                            name: "Grep",
                            argument: "coupon",
                            output: "app/Order.php",
                            state: .succeeded,
                            category: .search
                        ),
                        ToolCall(
                            id: "r\(index)",
                            name: "Read",
                            argument: "app/Order.php",
                            output: "",
                            state: .succeeded,
                            category: .read
                        ),
                    ])
                )
            )
            items.append(
                .edit(
                    FileEdit(
                        id: "e\(index)",
                        path: "/Users/dev/shop/app/Order.php",
                        hunks: hunks,
                        additions: 2,
                        deletions: 1
                    )
                )
            )
            items.append(
                .toolCall(
                    ToolCall(
                        id: "b\(index)",
                        name: "Bash",
                        argument: "vendor/bin/phpunit",
                        output: output,
                        state: .succeeded
                    )
                )
            )
            items.append(.answer(markdown: answer))
        }
        return items
    }
}
