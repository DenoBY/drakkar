import CoreGraphics
import Testing

@testable import DrakkarUI

@Suite("StatusPathElision")
struct StatusPathElisionTests {
    private let path = "app/Domains/Billing/ChargesAiTokens.php"

    private func fit(_ width: CGFloat) -> String {
        StatusPathElision.fit(path, width: width) { CGFloat($0.count) }
    }

    @Test("a path that fits stays whole")
    func whole() {
        #expect(fit(100) == path)
    }

    @Test("folders give way in the middle, the file name stays")
    func middle() {
        #expect(fit(CGFloat(path.count - 1)) == "app/Domains/…/ChargesAiTokens.php")
        #expect(fit(25) == "app/…/ChargesAiTokens.php")
    }

    @Test("only the file name is left when nothing else fits")
    func nameOnly() {
        #expect(fit(5) == "ChargesAiTokens.php")
        #expect(StatusPathElision.fit("README.md", width: 2) { CGFloat($0.count) } == "README.md")
        #expect(StatusPathElision.fit("docs/README.md", width: 2) { CGFloat($0.count) } == "README.md")
    }
}
