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

    @Test("The open paren is the innermost one still open on the caret line")
    func openParen() {
        let (text, caret) = split("$table->string('name')->after(foo(1), |")
        #expect(SignatureScope.openParen(at: caret, in: text) == text.range(of: "after(").location + 5)
        let (closed, end) = split("$table->after('a');|")
        #expect(SignatureScope.openParen(at: end, in: closed) == nil)
        let (nextLine, start) = split("foo(\n    1, |")
        #expect(SignatureScope.openParen(at: start, in: nextLine) == nil)
        let (quoted, inQuote) = split("bar('(', |")
        #expect(SignatureScope.openParen(at: inQuote, in: quoted) == 3)
    }
}
