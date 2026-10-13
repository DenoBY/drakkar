import AppKit
import DrakkarCore

/// The coloured tile with a project's initials: Welcome rows and the project picker.
final class ProjectTile: Surface {
    private let initials: TextLabel

    /// Creates a tile; its size comes from its frame.
    ///
    /// - Parameters:
    ///   - initials: One or two letters, from ``WelcomeStore/initials(of:)``.
    ///   - tint: Palette index, from ``WelcomeStore/tint(of:)``.
    ///   - font: Font of the letters, which differs with the size of the tile.
    init(initials: String, tint: Int, font: NSFont) {
        self.initials = TextLabel(initials, font: font, color: Theme.Color.backdrop)
        self.initials.alignment = .center
        super.init(background: WelcomeTiles.color(tint), cornerRadius: DesignTokens.Radius.sm)
        addSubview(self.initials)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        place(initials, x: 0, height: bounds.height, width: bounds.width)
    }
}
