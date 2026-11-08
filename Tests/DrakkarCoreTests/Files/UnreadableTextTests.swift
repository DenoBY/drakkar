import DrakkarCore
import DrakkarModel
import Testing

struct UnreadableTextTests {
    @Test("The sentence names the file and why it has no text")
    func sentences() {
        #expect(UnreadableText.binary.sentence(name: "logo.png", use: "show") == "logo.png is a binary file")
        #expect(UnreadableText.notUTF8.sentence(name: "legacy.csv", use: "show") == "legacy.csv is not UTF-8 text")
        #expect(
            UnreadableText.tooLarge(bytes: 3_100_000).sentence(name: "dump.sql", use: "show")
                == "dump.sql is too large to show (3.1 MB)"
        )
        #expect(
            UnreadableText.tooLarge(bytes: 3_100_000).sentence(name: "dump.sql", use: "edit")
                == "dump.sql is too large to edit (3.1 MB)"
        )
    }

    @Test("A size reads in English whatever the Mac's region")
    func sizeInEnglish() {
        #expect(UnreadableText.size(3_100_000) == "3.1 MB")
        #expect(UnreadableText.size(2_500_000_000) == "2.5 GB")
    }
}
