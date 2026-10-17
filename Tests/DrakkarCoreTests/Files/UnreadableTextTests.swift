import DrakkarCore
import Testing

struct UnreadableTextTests {
    @Test("The sentence names the file and why it has no text")
    func sentences() {
        #expect(UnreadableText.binary.sentence(name: "logo.png", use: "show") == "logo.png is a binary file")
        #expect(UnreadableText.notUTF8.sentence(name: "legacy.csv", use: "show") == "legacy.csv is not UTF-8 text")
        let size = UnreadableText.size(3_100_000)
        #expect(
            UnreadableText.tooLarge(bytes: 3_100_000).sentence(name: "dump.sql", use: "show")
                == "dump.sql is too large to show (\(size))"
        )
        #expect(
            UnreadableText.tooLarge(bytes: 3_100_000).sentence(name: "dump.sql", use: "edit")
                == "dump.sql is too large to edit (\(size))"
        )
    }
}
