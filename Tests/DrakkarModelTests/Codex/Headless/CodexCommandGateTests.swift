import Foundation
import Testing

@testable import DrakkarModel

@Suite("Commands of a Codex run")
struct CodexCommandGateTests {
    private static let gate = CodexCommandGate(allowed: ["git log", "npm test"])

    @Test(
        "A listed command runs with any words, and so do commands that read",
        arguments: [
            "git log", "git log --oneline -3 -- 'a b.txt'", "git   log | head -5", "npm test 2>&1 | tail -20",
            "ls -la && cat PROMPT.md; pwd", "cat data/*.json 2>/dev/null", "rg -n \"foo|bar\" src",
            "sed -n '1,120p' a.txt",
            "sed -n '1,2p;5p' a", "find . -name '*.swift' -maxdepth 2", "grep -rn x . || true",
            "echo \"$HOME costs 5\"",
            "wc -l a.txt; rg -l foo -g '*.swift'", "grep -A3 -rn 'имя' src", "sort -t, -k2 a",
            "jq '.a | keys' data/x.json", "sort a.txt | uniq -c",
            "apply_patch <<'EOF'\n*** Begin Patch\n*** Add File: data/a\n+$(x)\n*** End Patch\nEOF\n",
        ]
    )
    func allowed(command: String) {
        #expect(Self.gate.refusal(of: command) == nil)
    }

    @Test(
        "What is not listed, or could hide it, does not run",
        arguments: [
            "", "git push", "git logs", "gitlog", "git", "npm install", "curl example.com", "/tmp/cat a", "PATH=. ls",
            "git log; npm install", "git log && rm -rf data", "git log\nrm a", "git log | sh", "git log & rm a",
            "git log $(rm a)", "git log `rm a`", "cat <(rm a)", "echo x > PROMPT.md", "echo x >> data/a", "cat < a",
            "\"$X\" a", "$X", "g\"$X\" log", "ls ${X:-$(rm a)}", "(rm a)", "{ rm a; }", "! rm a",
            "for i in a; do rm $i; done",
            "find . -exec rm {} +", "find . -exec rm '{}' +", "find . -delete", "find . $X", "find *", "find . -ok rm",
            "rg --pre=sh x", "rg --pre sh x", "rg -z x", "rg -nz x", "sort -o PROMPT.md a", "uniq a PROMPT.md",
            "sort --compress-program=sh a",
            "sed -i s/a/b/ a", "sed -n '1e rm a' a", "sed -n '1p' -i a", "sed -n '1w x' a", "sed p a",
            "grep --filter='*:rm' x",
            "cat 'a", "cat \"a", "cat a \\", "ls {-a,-b}", "ls >/dev/nullx", "ls 2>&1x", "eval ls", "command rm a",
            "xargs rm",
            "cat a\r\nrm a", "git\u{2028}log", "apply_patch <<EOF\n$(rm a)\nEOF", "apply_patch <<'EOF'\nx\nEOF\nrm a",
            "apply_patch <<'EOF'\nx\nEOF\nrm a\nEOF", "ls $'\\x3b' $(rm)", "find . \"-ex\\\nec\" touch a ';'",
            "echo \"$\\\n(rm a)\"", "find . $\"-exec\" rm ';'", "cat a \\\n b",
            "cat a\\\r\nrm a", "echo \"$(\u{301};rm a)\"", "echo `\u{301}rm a`", "find . \u{37E}echo -exec rm ';'",
            "apply_patch <<'EOF'\nx\r\nEOF\nrm a\nEOF", "apply_patch <<\u{A0}'EOF'\n\u{A0}EOF\nrm a\nEOF",
            "printf -v 'functions[cat]' %s rm; cat a", "test -v 'a[$(rm)]'",
            "find . $=X", "ls $X[1]", "ls $X:h", "rg -.z x", "sort -uo a b", "find . -fprint a", "cat a\u{7F}",
            "[ -f a ]",
            "env ls", "sh -c ls", "ls #\nrm a",
        ]
    )
    func refused(command: String) {
        #expect(Self.gate.refusal(of: command) != nil)
    }

    @Test("The refusal names the command and what runs")
    func words() {
        #expect(
            Self.gate.refusal(of: "cat a; npm install left")
                == "Not allowed in this automation: npm install left. It runs "
                + "only git log, npm test, and commands that read, such as cat, ls, rg and sed -n. Write files in data/ "
                + "with apply_patch."
        )
        #expect(
            CodexCommandGate(allowed: []).refusal(of: "git log")?.contains("It runs only commands that read") == true
        )
    }

    @Test("A hook's call is checked by its command; an edit and a server's tool are not commands; nonsense is refused")
    func calls() {
        func refusal(_ call: String) -> String? { Self.gate.refusal(ofCall: Data(call.utf8)) }
        #expect(refusal(#"{"tool_name":"Bash","tool_input":{"command":"git log"}}"#) == nil)
        #expect(refusal(#"{"tool_name":"Bash","tool_input":{"command":"rm a"}}"#) != nil)
        #expect(refusal(#"{"tool_name":"apply_patch","tool_input":{"command":"*** Begin Patch"}}"#) == nil)
        #expect(refusal(#"{"tool_name":"mcp__drakkar__inbox_report","tool_input":{"command":"rm"}}"#) == nil)
        #expect(refusal(#"{"tool_name":"other","tool_input":{"command":"rm a"}}"#) != nil)
        #expect(refusal(#"{"tool_name":"update_plan","tool_input":{}}"#) == nil)
        #expect(refusal(#"{"tool_name":"other","tool_input":{"command":["rm"]}}"#) != nil)
        for broken in ["", "{", "[]", #"{"tool_name":"Bash"}"#, #"{"tool_name":"Bash","tool_input":{"command":1}}"#] {
            #expect(refusal(broken) != nil)
        }
    }
}
