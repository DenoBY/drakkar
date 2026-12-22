import DrakkarCore
import Testing

@testable import DrakkarUI

@MainActor
@Suite("A bordered button of Settings lights under the pointer in every size")
struct KitButtonHoverTests {
    private func fill(_ size: KitButton.Size, isEnabled: Bool = true, isOpen: Bool = false, hovering: Bool) -> RGBA? {
        var button = KitButton(title: "Install in terminal", size: size) {}
        button.isEnabled = isEnabled
        button.isOpen = isOpen
        return button.fill(hovering: hovering, pressing: false)
    }

    @Test(
        "At rest it has no fill, under the pointer the selected surface",
        arguments: [KitButton.Size.regular, .small]
    )
    func lights(size: KitButton.Size) {
        #expect(fill(size, hovering: false) == nil)
        #expect(fill(size, hovering: true) == Theme.Color.surfaceSelected)
        #expect(fill(size, isEnabled: false, hovering: true) == nil)
    }

    @Test("A small one stays pressed under the pointer while what it opened is shown")
    func openSmall() {
        #expect(fill(.small, isOpen: true, hovering: true) == Theme.Color.surfacePressed)
    }
}
