import AppKit
import DrakkarCore
import DrakkarState

/// `[ ▭ All projects ▾ ]` in the header of Review of a copy of several repositories: the project it shows, in a
/// track as the compare switch's; a click opens the list of projects.
package final class ReviewProjectPicker: SegmentTrack {
    /// The picker was pressed, from the segment given.
    var onPress: ((NSView) -> Void)?
    /// Highlighted while its menu is open.
    var isOpen = false {
        didSet { segment.isSelected = isOpen }
    }
    private let segment = Face()

    init() {
        super.init(size: .medium)
        toolTip = "Show the changes of one project"
        setAccessibilityElement(true)
        setAccessibilityRole(.popUpButton)
        segment.onPress = { [weak self] in
            guard let self else { return }
            self.onPress?(self.segment)
        }
        addSubview(segment)
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The project shown, as the picker names it: `All projects`, `api`.
    package var name: String {
        segment.name
    }

    /// Names the project shown: `All projects`, or the one picked.
    func show(_ name: String) {
        guard segment.name != name else { return }
        segment.name = name
        setAccessibilityLabel("Project: \(name)")
        needsLayout = true
    }

    /// Opens the list of projects, as a click does.
    package func press() {
        onPress?(segment)
    }

    override package func accessibilityPerformPress() -> Bool {
        press()
        return true
    }

    override package var fittingSize: NSSize {
        NSSize(width: segment.fittingWidth + size.edge * 2, height: size.height)
    }

    /// The narrowest the picker gets in a narrow header: the name down to `…`.
    package var minimumWidth: CGFloat {
        segment.minimumWidth + size.edge * 2
    }

    /// The width with the name cut in the middle to a few characters at each end, `rad-…tend`: how far it
    /// shortens before the header's links go.
    package var shortenedWidth: CGFloat {
        segment.shortenedWidth + size.edge * 2
    }

    override package func layout() {
        super.layout()
        segment.frame = segmentFrame(x: size.edge, width: max(0, bounds.width - size.edge * 2))
    }

    /// The folder, the project's name and the chevron.
    private final class Face: SegmentCell {
        var name: String {
            get { label.stringValue }
            set { label.stringValue = newValue }
        }
        private let folder = IconView(.folder, size: ReviewMetrics.projectPickerIcon, color: Theme.Color.textBody)
        private let label = TextLabel("", font: SegmentedControl.Size.medium.font, color: Theme.Color.textBody)
        private let chevron = IconView(.chevronDown, size: ReviewMetrics.compareChevron, color: Theme.Color.textBody)

        init() {
            super.init(size: .medium, role: nil, chosenFill: Theme.Color.surfaceSelected)
            // Both ends of a long name tell projects apart: `radar-reports-2-frontend` keeps `rada` and `tend`.
            label.lineBreakMode = .byTruncatingMiddle
            [folder, label, chevron].forEach(addSubview)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) is not supported")
        }

        override func tint(_ color: RGBA) {
            label.color = color
            folder.color = color
            chevron.color = color
        }

        /// The paddings, the folder, the chevron and the gaps between them: all but the name.
        private var chrome: CGFloat {
            size.segmentPadding + ReviewMetrics.projectPickerIcon + DesignTokens.Space.s6
                + DesignTokens.Space.s6 + ReviewMetrics.compareChevron + ReviewMetrics.compareBaseRight
        }

        var fittingWidth: CGFloat {
            chrome + label.fittingWidth
        }

        var minimumWidth: CGFloat {
            chrome + label.ellipsisWidth
        }

        var shortenedWidth: CGFloat {
            chrome + label.middleShortenedWidth(keeping: 4)
        }

        override func layout() {
            super.layout()
            let height = bounds.height
            let icon = ReviewMetrics.projectPickerIcon
            var x = size.segmentPadding
            folder.frame = NSRect(x: x, y: (height - icon) / 2, width: icon, height: icon)
            x += icon + DesignTokens.Space.s6
            let width = min(label.fittingWidth, max(0, bounds.width - chrome))
            place(label, x: x, height: height, width: width)
            let chevronSide = ReviewMetrics.compareChevron
            chevron.frame = NSRect(
                x: bounds.width - ReviewMetrics.compareBaseRight - chevronSide,
                y: (height - chevronSide) / 2,
                width: chevronSide,
                height: chevronSide
            )
        }
    }
}
