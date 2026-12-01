import AppKit
import DrakkarState
import Testing

@testable import DrakkarUI

@Suite("Git log branch tree: picking several branches")
struct BranchTreeSelectionTests {
    private func key(_ ref: String, in project: String? = nil) -> BranchKey {
        BranchKey(project: project, ref: "refs/heads/\(ref)")
    }

    private var shown: [BranchKey] {
        ["a", "b", "c", "d", "e"].map { key($0) }
    }

    @Test("Selected rows next to each other round the block's outer corners; apart, each is a block of its own")
    func corners() {
        let corners = BranchTree.selectionCorners([true, true, true, false, true, false])
        #expect(corners == [.top, [], .bottom, .all, .all, .all])
        #expect(BranchTree.selectionCorners([true, true]) == [.top, .bottom])
        #expect(BranchTree.selectionCorners([]).isEmpty)
    }

    @Test("⇧-click picks the shown branches from the anchor, up or down, and keeps the anchor")
    func range() {
        var selection = BranchTreeSelection()
        selection.pick(key("b"))
        selection.extend(to: key("d"), shown: shown)
        #expect(selection.keys == [key("b"), key("c"), key("d")])
        selection.extend(to: key("a"), shown: shown)
        #expect(selection.keys == [key("a"), key("b")])
        #expect(selection.anchor == key("b"))
    }

    @Test("⇧-click with the anchor folded away picks the branch alone and starts the range there")
    func rangeWithoutAnchor() {
        var selection = BranchTreeSelection()
        selection.pick(key("x"))
        selection.extend(to: key("c"), shown: shown)
        #expect(selection.keys == [key("c")])
        #expect(selection.anchor == key("c"))
    }

    @Test("⌘-click adds or removes a branch and moves the anchor, whose range then starts there")
    func toggle() {
        var selection = BranchTreeSelection()
        selection.pick(key("a"))
        selection.toggle(key("d"))
        #expect(selection.keys == [key("a"), key("d")])
        selection.toggle(key("a"))
        #expect(selection.keys == [key("d")])
        #expect(selection.anchor == key("a"))
        selection.extend(to: key("c"), shown: shown)
        #expect(selection.keys == [key("a"), key("b"), key("c")])
    }

    @Test("Branches of different projects and remote ones are picked together")
    func mixed() {
        var selection = BranchTreeSelection()
        let remote = BranchKey(project: "api", ref: "refs/remotes/origin/a")
        selection.pick(key("a", in: "web"))
        selection.toggle(key("a", in: "api"))
        selection.toggle(remote)
        #expect(selection.keys == [key("a", in: "web"), key("a", in: "api"), remote])
    }

    @Test("HEAD is picked alone: picking it drops the branches, a branch's click or ⌘-click drops it")
    func head() {
        var selection = BranchTreeSelection()
        selection.pick(key("a"))
        selection.toggle(key("b"))
        selection.pickHead()
        #expect(selection.isHeadPicked)
        #expect(selection.keys.isEmpty)
        #expect(selection.anchor == nil)
        selection.toggle(key("c"))
        #expect(!selection.isHeadPicked)
        #expect(selection.keys == [key("c")])
        selection.pickHead()
        selection.pick(key("a"))
        #expect(!selection.isHeadPicked)
    }

    @Test("A reload drops the branches gone, and the anchor with its branch")
    func prune() {
        var selection = BranchTreeSelection()
        selection.pick(key("a"))
        selection.toggle(key("c"))
        selection.keep(only: [key("a"), key("b")])
        #expect(selection.keys == [key("a")])
        #expect(selection.anchor == nil)
    }
}
