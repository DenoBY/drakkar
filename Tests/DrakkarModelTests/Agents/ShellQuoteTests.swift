import Testing

@testable import DrakkarModel

@Suite("ShellQuote")
struct ShellQuoteTests {
    @Test("A word keeps single quotes and leaves safe words alone")
    func word() {
        #expect(ShellQuote.word("plain-word_1.2") == "plain-word_1.2")
        #expect(ShellQuote.word("") == "''")
        #expect(ShellQuote.word("it's") == #"'it'\''s'"#)
        #expect(ShellQuote.word("$HOME") == "'$HOME'")
        #expect(ShellQuote.word("=ls") == "'=ls'")
        #expect(ShellQuote.word("a=b") == "a=b")
    }

    @Test("Quoted puts every word in single quotes, a safe one too")
    func quoted() {
        #expect(ShellQuote.quoted("proxy") == "'proxy'")
        #expect(ShellQuote.quoted("") == "''")
        #expect(ShellQuote.quoted("it's $HOME") == #"'it'\''s $HOME'"#)
    }
}
