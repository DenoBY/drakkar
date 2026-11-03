import Foundation
import Testing

@testable import DrakkarState

@Suite("⌘-hover definition link")
struct DefinitionLinkTests {
    @Test("Identifiers: letters, digits, _ and $; not numbers, spaces or punctuation")
    func identifiers() {
        let text = "let total_1 = $value + 42.0" as NSString
        #expect(DefinitionLink.identifier(at: 6, in: text) == 4..<11)
        #expect(DefinitionLink.identifier(at: 4, in: text) == 4..<11)
        #expect(DefinitionLink.identifier(at: 15, in: text) == 14..<20)
        #expect(DefinitionLink.identifier(at: 3, in: text) == nil)
        #expect(DefinitionLink.identifier(at: 12, in: text) == nil)
        #expect(DefinitionLink.identifier(at: 23, in: text) == nil)
        #expect(DefinitionLink.identifier(at: 99, in: text) == nil)
    }

    @Test("⌘ over a word asks once; a target makes it a link until ⌘ is released")
    func linkLifecycle() {
        var link = DefinitionLink()
        var action = link.hover(4..<11, isCommandDown: false)
        #expect(action == .none)
        action = link.hover(4..<11, isCommandDown: true)
        guard case .request(let request) = action else {
            Issue.record("⌘ over a word should ask")
            return
        }
        #expect(request.word == 4..<11)
        // Moving within the same word while the answer is on its way asks nothing new.
        action = link.hover(4..<11, isCommandDown: true)
        #expect(action == .none)
        #expect(link.link == nil)
        let changed = link.answered(request, hasTarget: true)
        #expect(changed)
        #expect(link.link == 4..<11)
        action = link.hover(4..<11, isCommandDown: false)
        #expect(action == .none)
        #expect(link.link == nil)
        // The answer is kept: ⌘ again shows the link without asking.
        action = link.hover(4..<11, isCommandDown: true)
        #expect(action == .none)
        #expect(link.link == 4..<11)
    }

    @Test("No target: no link, and the word is not asked about again")
    func noTarget() {
        var link = DefinitionLink()
        guard case .request(let request) = link.hover(0..<3, isCommandDown: true) else {
            Issue.record("Expected a request")
            return
        }
        let changed = link.answered(request, hasTarget: false)
        #expect(!changed)
        #expect(link.link == nil)
        #expect(link.answer(for: 0..<3) == false)
        var action = link.hover(nil, isCommandDown: true)
        #expect(action == .none)
        action = link.hover(0..<3, isCommandDown: true)
        #expect(action == .none)
    }

    @Test("Moving off, releasing ⌘ or editing drops the request; its late answer is ignored")
    func staleAnswers() {
        var link = DefinitionLink()
        guard case .request(let first) = link.hover(0..<3, isCommandDown: true) else {
            Issue.record("Expected a request")
            return
        }
        var action = link.hover(nil, isCommandDown: true)
        #expect(action == .cancel)
        var changed = link.answered(first, hasTarget: true)
        #expect(!changed)
        #expect(link.answer(for: 0..<3) == nil)

        guard case .request(let second) = link.hover(0..<3, isCommandDown: true) else {
            Issue.record("Expected a new request")
            return
        }
        #expect(second != first)
        changed = link.answered(second, hasTarget: true)
        #expect(changed)
        action = link.textChanged()
        #expect(action == .none)
        #expect(link.link == nil)
        #expect(link.answer(for: 0..<3) == nil)

        guard case .request(let third) = link.hover(5..<8, isCommandDown: true) else {
            Issue.record("Expected a request")
            return
        }
        action = link.hover(5..<8, isCommandDown: false)
        #expect(action == .cancel)
        changed = link.answered(third, hasTarget: true)
        #expect(!changed)
    }

    @Test("Another word while one is pending asks about the new one")
    func switchWords() {
        var link = DefinitionLink()
        _ = link.hover(0..<3, isCommandDown: true)
        guard case .request(let request) = link.hover(5..<8, isCommandDown: true) else {
            Issue.record("Expected a request")
            return
        }
        #expect(request.word == 5..<8)
    }
}
