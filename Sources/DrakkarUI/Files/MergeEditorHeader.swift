import AppKit
import DrakkarCore
import DrakkarModel

/// `fix-reattach workspace … read-only` over the left column, `Result fix-reattach after the merge` over the
/// middle one, `main target … read-only` over the right one.
final class MergeEditorHeader: Surface {
    var columns = MergeEditorColumns(width: 0, maxNumber: 0) {
        didSet { if columns != oldValue { needsLayout = true } }
    }
    private let titles: [Title]

    /// The labels over one column.
    private struct Title {
        var mark: TextLabel?
        var name: TextLabel
        var role: TextLabel
        var readOnly: TextLabel?
    }

    init(_ input: MergeEditorInput) {
        func title(_ name: String, _ role: String, agent: AgentKind? = nil, readOnly: Bool) -> Title {
            Title(
                mark: agent.map { TextLabel(mark: $0, style: DesignTokens.Text.body) },
                name: TextLabel(name, style: DesignTokens.Text.bodyStrong, color: Theme.Color.textPrimary),
                role: TextLabel(role, style: DesignTokens.Text.small, color: Theme.Color.textMuted),
                readOnly: readOnly
                    ? TextLabel("read-only", style: DesignTokens.Text.caption, color: Theme.Color.textMuted) : nil
            )
        }
        titles = [
            title(input.leftSide.name, input.leftSide.role, agent: input.leftSide.agent, readOnly: true),
            title("Result", input.resultRole, readOnly: false),
            title(input.rightSide.name, input.rightSide.role, agent: input.rightSide.agent, readOnly: true),
        ]
        super.init(background: Theme.Color.surfaceSidebar)
        dividers = [.bottom]
        for title in titles {
            [title.mark, title.name, title.role].compactMap(\.self).forEach(addSubview)
            if let readOnly = title.readOnly { addSubview(readOnly) }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        typealias Dims = MergeEditorMetrics
        let height = bounds.height
        for (column, title) in zip(MergeEditorLayout.Column.allCases, titles) {
            let x = columns.codeX(column)
            var end = x + columns.codeWidth(column) - Dims.headerRight
            if let readOnly = title.readOnly {
                let width = readOnly.fittingWidth
                place(readOnly, x: end - width, height: height, width: width)
                end -= width + Dims.headerGap
            }
            var labelX = x + Dims.headerLeft
            for label in [title.mark, title.name, title.role].compactMap(\.self) {
                let width = min(label.fittingWidth, max(0, end - labelX))
                place(label, x: labelX, height: height, width: width)
                labelX += width + Dims.headerGap - DesignTokens.Space.s4
            }
        }
    }
}

/// The folder after the title (`Sources/DrakkarState/Review`, `project root`) and the tag: `synced file`,
/// `changed on disk`.
final class MergeEditorAccessory: FlippedView {
    private let folder: TextLabel
    private let tagBox: Surface?
    private let tagLabel: TextLabel

    init(path: String, tag: String?) {
        let directory = (path as NSString).deletingLastPathComponent
        folder = TextLabel(
            directory.isEmpty ? "project root" : directory,
            style: DesignTokens.Text.monoSmall,
            color: Theme.Color.textMuted
        )
        tagLabel = TextLabel(tag ?? "", style: DesignTokens.Text.caption, color: Theme.Color.textMuted)
        tagBox = tag == nil ? nil : Surface(border: Theme.Color.borderControl, cornerRadius: DesignTokens.Radius.xs)
        super.init(frame: .zero)
        addSubview(folder)
        if let tag = tagBox {
            tag.addSubview(tagLabel)
            addSubview(tag)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private var tagWidth: CGFloat { tagLabel.fittingWidth + MergeEditorMetrics.tagPadding * 2 - DesignTokens.Space.s4 }

    override var fittingSize: NSSize {
        typealias Dims = MergeEditorMetrics
        let width = folder.fittingWidth + (tagBox == nil ? 0 : Dims.accessoryGap - DesignTokens.Space.s4 + tagWidth)
        return NSSize(width: width, height: Dims.tagHeight)
    }

    override func layout() {
        super.layout()
        typealias Dims = MergeEditorMetrics
        let folderWidth = min(folder.fittingWidth, bounds.width)
        place(folder, x: 0, height: bounds.height, width: folderWidth)
        guard let tag = tagBox else { return }
        let x = folderWidth + Dims.accessoryGap - DesignTokens.Space.s4
        tag.frame = NSRect(x: x, y: 0, width: max(0, min(tagWidth, bounds.width - x)), height: Dims.tagHeight)
        tag.place(
            tagLabel,
            x: Dims.tagPadding - DesignTokens.Space.s2,
            height: Dims.tagHeight,
            width: tagLabel.fittingWidth
        )
    }
}
