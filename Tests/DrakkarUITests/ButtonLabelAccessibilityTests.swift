import AppKit
import DrakkarState
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Button names to VoiceOver")
struct ButtonLabelAccessibilityTests {
    @Test("A button keeps the accessibility label it is given; without one it reads its title, else its tooltip")
    func labels() {
        let icon = ChromeButton(icon: .eyeOff, style: .statusIcon)
        icon.setAccessibilityLabel("Show excluded folders")
        #expect(icon.accessibilityLabel() == "Show excluded folders")
        let titled = ChromeButton("Run", style: .secondary)
        #expect(titled.accessibilityLabel() == "Run")
        let tipped = ChromeButton(icon: .search, style: .statusIcon)
        tipped.toolTip = "Search"
        #expect(tipped.accessibilityLabel() == "Search")
    }

    @Test("The tree's header buttons are named: their icons alone say nothing")
    func treeControls() {
        let controls = TreeControls(locates: true, togglesExcluded: true)
        let names = controls.subviews.compactMap { ($0 as? ChromeButton)?.accessibilityLabel() }
        #expect(names == ["Select opened file", "Expand all", "Collapse all", "Show excluded folders"])
    }

    @Test("The eye says what a press does: show the excluded folders, or hide them again")
    func eyeToggles() throws {
        let controls = TreeControls(locates: false, togglesExcluded: true)
        let eye = try #require(controls.subviews.compactMap { $0 as? ChromeButton }.last)
        let folds = TreeFolds(canExpand: false, canCollapse: false)
        controls.update(folds, hidesExcluded: false)
        #expect(eye.accessibilityLabel() == "Hide excluded folders")
        controls.update(folds, hidesExcluded: true)
        #expect(eye.accessibilityLabel() == "Show excluded folders")
    }
}
