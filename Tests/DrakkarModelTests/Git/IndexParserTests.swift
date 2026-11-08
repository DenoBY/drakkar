import DrakkarModel
import Testing

@Suite("Index entries")
struct IndexParserTests {
    @Test("Entries of ls-files --stage -z keep mode, object, stage and a path with spaces and tabs")
    func entries() {
        let output = "100644 aaaa 0\tsrc/a b.txt\0100755 bbbb 2\trun\tme.sh\0garbage\0"
        #expect(
            GitParser.indexEntries(output) == [
                IndexEntry(mode: "100644", object: "aaaa", stage: 0, path: "src/a b.txt"),
                IndexEntry(mode: "100755", object: "bbbb", stage: 2, path: "run\tme.sh"),
            ]
        )
        #expect(GitParser.indexEntries("").isEmpty)
    }
}
