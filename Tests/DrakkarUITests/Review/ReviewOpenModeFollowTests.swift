import DrakkarCore
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Review follows Settings › Open files as")
struct ReviewOpenModeFollowTests {
    @Test("The diff opens in the setting's mode")
    func openingMode() {
        #expect(ReviewOpenModeFollow(.diff).openingMode == .changes)
        #expect(ReviewOpenModeFollow(.final).openingMode == .final)
    }

    @Test("A new setting switches the shown file at once; the same setting read again leaves it as picked")
    func followsChanges() {
        var follow = ReviewOpenModeFollow(.diff)
        #expect(follow.take(.diff) == nil)
        #expect(follow.take(.final) == .final)
        #expect(follow.take(.final) == nil)
        #expect(follow.take(.diff) == .changes)
        #expect(follow.take(.diff) == nil)
    }
}
