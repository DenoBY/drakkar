import Testing

@testable import DrakkarServices

@Suite("Tools of an old check as Claude Code's filters")
struct ClaudeToolFiltersTests {
    private typealias Filter = ClaudeToolFilters.Filter

    @Test("Names join one matcher, each pattern gets its own if; empty means every tool")
    func filters() {
        #expect(ClaudeToolFilters.filters("") == [Filter()])
        #expect(ClaudeToolFilters.filters("Edit, Write") == [Filter(matcher: "Edit|Write")])
        #expect(ClaudeToolFilters.filters("Edit|Write, Edit") == [Filter(matcher: "Edit|Write")])
        #expect(ClaudeToolFilters.filters("Bash: git commit*") == [Filter(matcher: "Bash", rule: "Bash(git commit *)")])
        #expect(ClaudeToolFilters.filters("Bash(npm test)") == [Filter(matcher: "Bash", rule: "Bash(npm test)")])
        #expect(ClaudeToolFilters.filters("Edit: src/*") == [Filter(matcher: "Edit", rule: "Edit(src/*)")])
        #expect(
            ClaudeToolFilters.filters("Write, Bash: git push *, Edit")
                == [Filter(matcher: "Write|Edit"), Filter(matcher: "Bash", rule: "Bash(git push *)")]
        )
    }

    @Test("Claude Code's prefix form Bash(cmd:*) keeps its colon inside the pattern")
    func prefixForm() {
        #expect(ClaudeToolFilters.filters("Bash(git:*)") == [Filter(matcher: "Bash", rule: "Bash(git:*)")])
        #expect(
            ClaudeToolFilters.filters("Bash(npm run test:*)") == [Filter(matcher: "Bash", rule: "Bash(npm run test:*)")]
        )
        #expect(ClaudeToolFilters.filters("mcp__x: run(a)") == [Filter(matcher: "mcp__x", rule: "mcp__x(run(a))")])
    }
}
