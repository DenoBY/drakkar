import DrakkarCore
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Open file search")
struct QuickOpenSearchTests {
    private let copy = QuickOpenCandidate.Copy(
        root: URL(filePath: "/project"),
        name: "main",
        files: laravelPaths(20_000),
        marks: [:]
    )

    @Test("Ranking leaves the main actor free: it keeps running other work until the results arrive")
    func ranksOffMain() async {
        let search = QuickOpenSearch()
        search.search("usercontroller", active: copy, others: [], limit: 200)
        #expect(search.matches.isEmpty)
        var turns = 0
        while !search.isSettled {
            turns += 1
            await Task.yield()
        }
        // Any turn proves the main actor ran other work while ranking; how many depends on machine load.
        #expect(turns > 0)
        #expect(search.matches.count == 200)
        #expect(search.matches.allSatisfy { $0.candidate.name.hasPrefix("UserController") })
    }

    @Test("Only the newest query's results are shown, however fast the keys come")
    func newestQueryWins() async {
        let search = QuickOpenSearch()
        for query in ["o", "or", "ord", "orde", "order", "orderj"] {
            search.search(query, active: copy, others: [], limit: 50)
        }
        await search.settle()
        #expect(search.isSettled)
        #expect(search.matches.first?.candidate.name.hasPrefix("OrderJob") == true)
    }

    @Test("A cancelled ranking stops and returns nothing")
    func cancelledRankingStops() async {
        let candidates = QuickOpen.candidates(active: copy, others: [])
        let task = Task.detached { QuickOpen.rank("user", in: candidates, limit: 50) }
        task.cancel()
        #expect(await task.value.isEmpty)
    }

    @Test("The subsequence check ignores case and wants the letters in order")
    func subsequence() {
        #expect(FuzzyMatcher.containsSubsequence("usco", in: "UserController.php"))
        #expect(FuzzyMatcher.containsSubsequence("", in: "a"))
        #expect(!FuzzyMatcher.containsSubsequence("cu", in: "Cart"))
        #expect(!FuzzyMatcher.containsSubsequence("aa", in: "a"))
    }
}
