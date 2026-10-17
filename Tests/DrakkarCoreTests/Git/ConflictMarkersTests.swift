import DrakkarCore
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
}
