import DrakkarCore
import Foundation
import Testing

@testable import DrakkarState

/// Paths of a Laravel project with its vendor folder tracked: `count` files in nested folders.
func laravelPaths(_ count: Int) -> [String] {
    let folders = [
        "app/Http/Controllers/Api/V1", "app/Http/Controllers/Admin", "app/Models", "app/Services/Billing",
        "app/Services/Orders", "app/Jobs", "database/migrations", "resources/views/admin/orders",
        "routes", "tests/Feature/Api", "tests/Unit/Services", "config",
        "vendor/laravel/framework/src/Illuminate/Support",
        "vendor/symfony/http-foundation", "vendor/nesbot/carbon/src/Carbon", "public/js/components",
    ]
    let words = ["User", "Order", "Invoice", "Payment", "Report", "Customer", "Product", "Shipment", "Account"]
    let kinds = ["Controller", "Service", "Request", "Resource", "Policy", "Test", "Job", "Event", "Listener"]
    return (0..<count).map { index in
        let folder = folders[index % folders.count]
        let name = words[index % words.count] + kinds[(index / words.count) % kinds.count]
        return "\(folder)/\(name)\(index).php"
    }
}

/// Times the work behind search fields per keystroke.
///
/// Run with `DRAKKAR_BENCH=1 swift test --filter SearchBenchmarks`.
@MainActor
@Suite("Search benchmarks", .enabled(if: ProcessInfo.processInfo.environment["DRAKKAR_BENCH"] != nil))
struct SearchBenchmarks {
    @Test("Open file ranks 20 000 files per keystroke")
    func quickOpen() async {
        let root = URL(filePath: "/project")
        let copy = QuickOpenCandidate.Copy(root: root, name: "main", files: laravelPaths(20_000), marks: [:])
        Self.measure("Open file candidates, 20 000 files", steps: 10) {
            _ = QuickOpen.candidates(active: copy, others: [])
        }
        let candidates = QuickOpen.candidates(active: copy, others: [])
        for query in ["u", "us", "user", "userco", "UserController1", "app/http"] {
            Self.measure("Open file rank '\(query)', 20 000 files", steps: 10) {
                _ = QuickOpen.rank(query, in: candidates, limit: 200)
            }
        }
        let search = QuickOpenSearch()
        search.search("", active: copy, others: [], limit: 200)
        await search.settle()
        Self.measure("Open file keystroke on the main actor, 20 000 files", steps: 10) {
            search.search("user", active: copy, others: [], limit: 200)
        }
        await search.settle()
    }

    @Test("Git log matches 1000 commits and lays out the graph")
    func gitLog() {
        let commits = (0..<1000).map { (index: Int) -> Commit in
            let parent = String(format: "%040x", (index + 1) * 7919)
            let date = Date(timeIntervalSince1970: 1_700_000_000 - Double(index) * 3600)
            return Commit(
                hash: String(format: "%040x", index * 7919),
                parents: index == 999 ? [] : [parent],
                author: ["Denis", "Anna", "Ivan"][index % 3],
                email: "dev@example.com",
                date: date,
                subject: "Fix the order total when a coupon \(index) applies twice"
            )
        }
        Self.measure("Git log text 'coupon 1', 1000 commits", steps: 20) {
            _ = GitLogStore.matching(commits, text: "coupon 1")
        }
        Self.measure("Git log graph, 1000 commits", steps: 20) {
            _ = CommitGraph.layout(commits)
        }
    }

    @Test("Sessions filter 3000 sessions")
    func sessions() {
        let now = Date()
        let rows = (0..<3000).map { index in
            SessionRow(
                summary: SessionSummary(
                    id: "\(index)",
                    cwd: URL(filePath: "/project"),
                    title: "Refactor the billing service and its tests, step \(index)",
                    titleSource: .generated,
                    branch: "feature/billing-\(index % 40)",
                    messageCount: 10,
                    startedAt: nil,
                    updatedAt: now.addingTimeInterval(-Double(index) * 1800),
                    entrypoint: "cli",
                    transcript: URL(filePath: "/t/\(index).jsonl")
                ),
                place: .main,
                liveness: .ended,
                when: "15:20"
            )
        }
        Self.measure("Sessions filter 'billing 1', 3000 sessions", steps: 20) {
            _ = SessionListing(
                rows: rows,
                filter: SessionFilter(text: "billing 1"),
                mainBranch: "main",
                now: now,
                calendar: .current
            )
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
