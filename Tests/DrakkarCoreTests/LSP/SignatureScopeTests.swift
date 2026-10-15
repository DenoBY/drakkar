import DrakkarCore
import Foundation
import Testing

struct SignatureScopeTests {
    /// The text with `|` taken out, and the offset where it was.
    private func split(_ marked: String) -> (text: NSString, caret: Int) {
        let text = marked as NSString
        let caret = text.range(of: "|").location
        return (text.replacingCharacters(in: NSRange(location: caret, length: 1), with: "") as NSString, caret)
    }

    private func isInside(_ marked: String, call: String = "after(") -> Bool {
        let (text, caret) = split(marked)
        let paren = text.range(of: call).location + (call as NSString).length - 1
        return SignatureScope.contains(caret: caret, paren: paren, in: text)
    }

    @Test("The caret inside the arguments keeps the hint")
    func inside() {
        #expect(isInside("$table->after(|"))
        #expect(isInside("$table->after('wqd|"))
        #expect(isInside("$table->after('a', |"))
        #expect(isInside("$table->after(|)"))
        #expect(isInside("$table->after(foo(1), |)"))
    }

    @Test("Past the matching paren, past a semicolon or before the paren, the hint closes")
    func outside() {
        #expect(!isInside("$table->after('wqdqwdwq')|"))
        #expect(!isInside("$table->after('wqdqwdwq');|"))
        #expect(!isInside("$table->after('wqdqwdwq');\n$table->string('x')|;"))
        #expect(!isInside("$table->aft|er('a')"))
        #expect(!isInside("$table->after('x'\n    ;\n$tab|le"))
    }

    @Test("Parens and semicolons inside strings do not end the arguments")
    func strings() {
        #expect(isInside("foo->after(')', \";\", |", call: "after("))
        #expect(isInside("foo->after('it\\'s )', |", call: "after("))
    }

    @Test("A closure argument has its own statements; a brace closing the outer block ends the call")
    func closures() {
        #expect(isInside("$x->after(function () { a(); |", call: "after("))
        #expect(!isInside("function f() { $x->after(1 }\n|", call: "after("))
    }

    @Test("A deleted or moved paren counts as outside")
    func staleParen() {
        let text = "$t->after" as NSString
        #expect(!SignatureScope.contains(caret: 9, paren: 8, in: text))
        #expect(!SignatureScope.contains(caret: 3, paren: 8, in: text))
    }

    @Test("The open paren is the innermost one still open at the caret, in a call begun above too")
    func openParen() {
        let (text, caret) = split("$table->string('name')->after(foo(1), |")
        #expect(SignatureScope.openParen(at: caret, in: text) == text.range(of: "after(").location + 5)
        let (closed, end) = split("$table->after('a');|")
        #expect(SignatureScope.openParen(at: end, in: closed) == nil)
        let (nextLine, start) = split("foo(\n    1, |")
        #expect(SignatureScope.openParen(at: start, in: nextLine) == 3)
        let (quoted, inQuote) = split("bar('(', |")
        #expect(SignatureScope.openParen(at: inQuote, in: quoted) == 3)
    }

    /// The user's migration: `->after()` typed without a `;`, the next statement on the line below.
    private static func migration(_ line: String) -> String {
        """
        <?php
        return new class extends Migration
        {
            public function up(): void
            {
                Schema::create('users', function (Blueprint $table) {
                    $table->bigIncrements('id');
        \(line)
                    $table->string('email')->unique();
                    $table->timestamp('email_verified_at')->nullable();
                });
            }
        };
        """
    }

    private func afterParen(_ text: NSString) -> Int {
        text.range(of: "after(").location + 5
    }

    @Test("An unterminated `->after()`: the hint is for `after` only with the caret between its parens")
    func unterminatedStatement() {
        let positions = [
            ("            $table->string('name')->after(|)", true),
            ("            $table->string('name')->after()|", false),
            ("            $table->string('name')->after() |", false),
        ]
        for (line, inside) in positions {
            let (text, caret) = split(Self.migration(line))
            #expect(SignatureScope.contains(caret: caret, paren: afterParen(text), in: text) == inside, "\(line)")
            #expect((SignatureScope.openParen(at: caret, in: text) == afterParen(text)) == inside, "\(line)")
        }
        // Down to the next line by an arrow or a click.
        let (text, _) = split(Self.migration("            $table->string('name')->after()|"))
        let nextLine = text.range(of: "            $table->string('email')").location
        for caret in [nextLine, nextLine + 12, nextLine + 20] {
            #expect(!SignatureScope.contains(caret: caret, paren: afterParen(text), in: text))
        }
        #expect(SignatureScope.openParen(at: nextLine + 12, in: text) == nil)
    }

    @Test("A completion that leaves the caret after `after()` finds no call to show a hint for")
    func caretAfterInsertedCall() {
        // The closure body is a block of its own: `Schema::create(` does not count either.
        let (text, caret) = split(Self.migration("            $table->string('name')->after()|"))
        #expect(SignatureScope.openParen(at: caret, in: text) == nil)
        let (unclosed, end) = split(Self.migration("            $table->string('name')->after(|"))
        #expect(SignatureScope.openParen(at: end, in: unclosed) == afterParen(unclosed))
    }

    @Test("`(` typed, then `)` typed: the hint for that `(` closes")
    func closedByTyping() {
        let (opened, caret) = split(Self.migration("            $table->string('name')->after(|"))
        let paren = SignatureScope.openParen(at: caret, in: opened)
        #expect(paren == afterParen(opened))
        let (closed, after) = split(Self.migration("            $table->string('name')->after()|"))
        #expect(!SignatureScope.contains(caret: after, paren: paren ?? -1, in: closed))
    }

    @Test("A statement ended by `;` or a block closed by `}` leaves no call open")
    func endedCalls() {
        let (statement, caret) = split("foo(1;\nbar|")
        #expect(SignatureScope.openParen(at: caret, in: statement) == nil)
        let (block, end) = split("if (a) { foo(1 }\n|")
        #expect(SignatureScope.openParen(at: end, in: block) == nil)
        let (body, inBody) = split("map(function ($x) {\n    $x->go(|")
        #expect(SignatureScope.openParen(at: inBody, in: body) == body.range(of: "go(").location + 2)
    }
}
