import DrakkarModel
import Testing

struct TerminalPressTests {
    private static let escape = "\u{1B}"

    private func read(_ parts: String...) -> [TerminalPress] {
        var reader = TerminalPressReader()
        return parts.flatMap { reader.read(Array($0.utf8)) }
    }

    @Test(arguments: [
        ("\r", TerminalKey.enter), ("\(escape)[13u", .enter), ("\(escape)[13;1:1u", .enter),
        ("\(escape)[57414u", .enter),
        ("\(escape)[13;65u", .enter), (escape, .escape), ("\(escape)[27u", .escape), ("\(escape)[27;1:2u", .escape),
        ("\u{3}", .controlC), ("\(escape)[99;5u", .controlC), ("\(escape)[99:67;133u", .controlC),
        ("3", .digit(3)), ("\(escape)[51u", .digit(3)), ("\(escape)[51;;51u", .digit(3)),
        ("\(escape)[57402u", .digit(3)),
    ])
    func keyThatMayAnswer(bytes: String, key: TerminalKey) {
        #expect(read(bytes) == [.key(key)])
    }

    @Test(arguments: [
        "a", "\u{44B}", " ", "yes, do it", "\(escape)[97u", "\(escape)[97:65;2u", "\(escape)[1099u",
        "\(escape)[200~1\r\(escape)[201~",
    ])
    func text(bytes: String) {
        #expect(read(bytes) == [.text])
    }

    @Test(arguments: [
        "\(escape)[A", "\(escape)OA", "\(escape)[1;5C", "\(escape)[3~", "\t", "\u{7F}", "\u{1}", "\(escape)\r",
        "\(escape)b",
        "\(escape)[13;2u", "\(escape)[13;1:3u", "\(escape)[27;5u", "\(escape)[51;5u", "\(escape)[99;5:3u",
        "\(escape)[9u",
        "\(escape)[127u", "\(escape)[57441;2u", "\(escape)[<0;3;11M", "\(escape)[<0;3;11m", "\(escape)[M 13",
        "\(escape)[200~\(escape)[201~", "\(escape)[", "\(escape)[u", "\(escape)[1;", "",
    ])
    func neitherKeyNorText(bytes: String) {
        #expect(read(bytes).isEmpty)
    }

    @Test func pressesOfOneChunkComeInOrder() {
        #expect(
            read("no\r\u{3}2\(Self.escape)") == [.text, .key(.enter), .key(.controlC), .key(.digit(2)), .key(.escape)]
        )
    }

    @Test func pasteCutBetweenChunksIsTextToItsEnd() {
        #expect(
            read("\(Self.escape)[200~1", "\r", "2\(Self.escape)[201~", "\r") == [.text, .text, .text, .key(.enter)]
        )
    }
}
