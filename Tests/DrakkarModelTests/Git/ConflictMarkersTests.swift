import DrakkarModel
import Foundation
import Testing

struct ConflictMarkersTests {
    @Test("A region git wrote counts, with CRLF lines too")
    func region() {
        let text = "a\n<<<<<<< Updated upstream\ntheirs\n=======\nmine\n>>>>>>> Stashed changes\nb\n"
        #expect(ConflictMarkers.present(in: Data(text.utf8)))
        #expect(ConflictMarkers.present(in: Data("<<<<<<< HEAD\r\nx\r\n=======\r\ny\r\n>>>>>>> topic\r\n".utf8)))
    }

    @Test("A resolved file, one lone marker or a closing marker first is no conflict")
    func noRegion() {
        #expect(ConflictMarkers.present(in: Data("resolved\n".utf8)) == false)
        #expect(ConflictMarkers.present(in: Data("Lines start with <<<<<<< in a conflict\n".utf8)) == false)
        #expect(ConflictMarkers.present(in: Data(">>>>>>> end\n<<<<<<< start\n".utf8)) == false)
        #expect(ConflictMarkers.present(in: Data()) == false)
    }

    @Test("Markers split between the pieces of a file read in parts are still found")
    func pieces() {
        let text = Data("x\n<<<<<<< HEAD\nmine\n=======\ntheirs\n>>>>>>> topic\n".utf8)
        for size in [1, 3, 7, 16] {
            var scanner = ConflictMarkers.Scanner()
            var offset = 0
            while offset < text.count {
                scanner.feed(text[offset..<min(offset + size, text.count)])
                offset += size
            }
            #expect(scanner.found, "pieces of \(size)")
        }
        var lone = ConflictMarkers.Scanner()
        lone.feed(Data("<<<<<<".utf8))
        lone.feed(Data("< HEAD\nx\n>>>>>>".utf8))
        #expect(lone.found == false)
        lone.feed(Data(">\n".utf8))
        #expect(lone.found)
    }

    @Test("Region starts are the opening lines of closed regions, a lone or reopened marker left out")
    func regionStarts() {
        let text = "a\n<<<<<<< HEAD\nmine\n=======\ntheirs\n>>>>>>> topic\nb\n<<<<<<< HEAD\nx\n>>>>>>> topic"
        #expect(ConflictMarkers.regionStarts(in: text) == [1, 7])
        #expect(ConflictMarkers.regionStarts(in: "<<<<<<< a\n<<<<<<< b\n>>>>>>> c\n") == [1])
        #expect(ConflictMarkers.regionStarts(in: "<<<<<<< HEAD\nmine\n") == [])
        #expect(ConflictMarkers.regionStarts(in: "x <<<<<<< y\n>>>>>>> z\n") == [])
        #expect(ConflictMarkers.regionStarts(in: "") == [])
    }

    @Test("A whole conflict needs <<<<<<<, ======= and >>>>>>> lines in order; a quoted marker is none")
    func wholeConflict() {
        #expect(ConflictMarkers.wholeConflict(in: "a\n<<<<<<< ws-3\nmine\n=======\ntheirs\n>>>>>>> main\n"))
        #expect(ConflictMarkers.wholeConflict(in: "<<<<<<<\r\nx\r\n=======\r\ny\r\n>>>>>>>\r\n"))
        #expect(!ConflictMarkers.wholeConflict(in: "Git writes:\n<<<<<<< HEAD\n"))
        #expect(!ConflictMarkers.wholeConflict(in: "<<<<<<< HEAD\nx\n>>>>>>> topic\n"))
        #expect(!ConflictMarkers.wholeConflict(in: ">>>>>>> a\n=======\n<<<<<<< b\n"))
        #expect(!ConflictMarkers.wholeConflict(in: "<<<<<<<x\n=======\n>>>>>>>\n"))
    }

    @Test("A whole conflict with labels needs those labels; a quoted conflict of HEAD and a branch is none")
    func labeledConflict() {
        let joined = "a\n<<<<<<< ws-3\nmine\n||||||| agreed\nold\n=======\ntheirs\n>>>>>>> main\n"
        #expect(ConflictMarkers.wholeConflict(in: joined, ours: "ws-3", theirs: "main"))
        #expect(!ConflictMarkers.wholeConflict(in: joined, ours: "ws-4", theirs: "main"))
        #expect(!ConflictMarkers.wholeConflict(in: joined, ours: "ws-3", theirs: "shop"))
        let quoted = "```\n<<<<<<< HEAD\nours\n=======\ntheirs\n>>>>>>> branch\n```\n"
        #expect(!ConflictMarkers.wholeConflict(in: quoted, ours: "ws-3", theirs: "main"))
        #expect(!ConflictMarkers.wholeConflict(in: "<<<<<<< ws-3\nx\n>>>>>>> main\n", ours: "ws-3", theirs: "main"))
    }

    @Test("A file's bytes hold a labeled conflict whether or not they are UTF-8")
    func labeledConflictInData() {
        let joined = Data("<<<<<<< ws-3\nmine\n=======\ntheirs\n>>>>>>> main\n".utf8)
        #expect(ConflictMarkers.wholeConflict(in: joined, ours: "ws-3", theirs: "main"))
        let latin = Data([0xE9, 0x0A]) + joined
        #expect(ConflictMarkers.wholeConflict(in: latin, ours: "ws-3", theirs: "main"))
        #expect(!ConflictMarkers.wholeConflict(in: latin, ours: "ws-3", theirs: "shop"))
    }
}
