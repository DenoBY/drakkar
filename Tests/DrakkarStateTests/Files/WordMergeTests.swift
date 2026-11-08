import DrakkarModel
import Testing

@testable import DrakkarState

@Suite("Joining a conflict whose sides changed different words")
struct WordMergeTests {
    @Test("Different words of one line are joined")
    func differentWords() {
        let merged = WordMerge.merge(
            base: ["        files = await diff()"],
            left: ["        files = await diff(ws)"],
            right: ["        files = try await diff()"]
        )
        #expect(merged == ["        files = try await diff(ws)"])
    }

    @Test("The same words changed differently stay a conflict")
    func sameWord() {
        let merged = WordMerge.merge(
            base: ["        let way = Way.merge"],
            left: ["        let way = lastWay"],
            right: ["        let way = prefs.way"]
        )
        #expect(merged == nil)
    }

    @Test("Edits that touch with no word of the base between them stay a conflict")
    func touchingEdits() {
        #expect(WordMerge.merge(base: ["call(x)"], left: ["call(y)"], right: ["call(x, z)"]) == nil)
        #expect(WordMerge.merge(base: ["a = b"], left: ["a = bc"], right: ["a = b;"]) == nil)
    }

    @Test("The same edit on both sides is taken once, next to the other side's own edit")
    func sameEdit() {
        let merged = WordMerge.merge(
            base: ["let a = one + two"],
            left: ["var a = uno + two"],
            right: ["var a = one + dos"]
        )
        #expect(merged == ["var a = uno + dos"])
    }

    @Test("A side that deleted the lines stays a conflict")
    func deletedLines() {
        #expect(WordMerge.merge(base: ["a = 1", "b = 2"], left: [], right: ["a = 1", "b = 20"]) == nil)
    }

    @Test("Both sides inserting where the base has nothing stay a conflict")
    func bothInserted() {
        #expect(WordMerge.merge(base: [], left: ["let a = 1"], right: ["let b = 2"]) == nil)
    }

    @Test("Edits in different lines of one conflict are joined")
    func differentLines() {
        let merged = WordMerge.merge(base: ["a = 1", "b = 2"], left: ["a = 10", "b = 2"], right: ["a = 1", "b = 20"])
        #expect(merged == ["a = 10", "b = 20"])
    }

    @Test("A line added on one side is joined with a word the other side changed")
    func addedLine() {
        let merged = WordMerge.merge(
            base: ["    files = await diff()"],
            left: ["    files = await diff()", "    count += 1"],
            right: ["    files = try await diff()"]
        )
        #expect(merged == ["    files = try await diff()", "    count += 1"])
    }

    @Test("A line emptied on one side and deleted on the other stays a conflict")
    func emptiedAgainstDeleted() {
        #expect(WordMerge.merge(base: ["x"], left: [""], right: []) == nil)
    }

    @Test("A side too long to match by words stays a conflict")
    func tooLong() {
        let long = String(repeating: "a ", count: WordDiff.maximumLineLength)
        #expect(WordMerge.merge(base: ["x = 1"], left: ["x = 2"], right: ["x = 1 " + long]) == nil)
    }
}
