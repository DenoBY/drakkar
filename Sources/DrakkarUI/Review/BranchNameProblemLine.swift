import AppKit
import DrakkarCore
import DrakkarState

/// The red line under a branch name field: a dot, then why the name cannot be used with `Use name-2` for a taken
/// one, or a sentence of why the branch must not change now.
///
/// Push branch, Create pull request and Rename branch show the same words.
@MainActor
final class BranchNameProblemLine: FlippedView {
    /// Runs with the free name `Use name-2` offers.
    var onUseFree: ((String) -> Void)?
    private let dot = StatusDotView(.error, diameter: Metrics.dotMedium)
    private let problemLabel = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.statusError)
    private let sentenceLabel = TextLabel("", style: DesignTokens.Text.small, color: Theme.Color.statusError).wraps()
    private let useFree = ChromeButton("", style: .link)
    private var suggestion: String?

    init() {
        super.init(frame: .zero)
        useFree.textFont = DesignTokens.Text.small.nsFont
        useFree.onPress = { [weak self] in
            guard let self, let suggestion = self.suggestion else { return }
            self.onUseFree?(suggestion)
        }
        [dot, problemLabel, sentenceLabel, useFree].forEach(addSubview)
        show(nil, name: "", sentence: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// True while the line says nothing.
    var isEmpty: Bool { dot.isHidden }

    /// Shows the sentence when there is one, else the check's problem with `name`; nothing when neither says one.
    ///
    /// - Parameters:
    ///   - check: The check of `name`.
    ///   - name: The full branch name the check was made for.
    ///   - sentence: Why the branch must not change now, or another reason that outranks the check.
    func show(_ check: PushNameCheck?, name: String, sentence: String?) {
        let problem = check?.problem(for: name)
        dot.isHidden = problem == nil && sentence == nil
        problemLabel.isHidden = problem == nil || sentence != nil
        sentenceLabel.isHidden = sentence == nil
        sentenceLabel.stringValue = sentence ?? ""
        useFree.isHidden = true
        suggestion = nil
        if let check, problem != nil, sentence == nil {
            problemLabel.attributedStringValue = text(of: check, name: name)
            if case .takenLocally(let free?, _) = check { suggest(free) }
            if case .takenOnOrigin(let free?, _) = check { suggest(free) }
        }
        needsLayout = true
    }

    /// Shows `sentence`, its runs in fonts of their own, or nothing without one.
    func show(_ sentence: NSAttributedString?) {
        dot.isHidden = sentence == nil
        problemLabel.isHidden = true
        useFree.isHidden = true
        suggestion = nil
        sentenceLabel.isHidden = sentence == nil
        sentenceLabel.attributedStringValue = sentence ?? NSAttributedString()
        needsLayout = true
    }

    private func suggest(_ free: String) {
        suggestion = free
        useFree.title = "Use \(free)"
        useFree.isHidden = false
    }

    /// `Taken: feature/a is already a local branch`, the name in mono; the check's sentence for any other problem.
    private func text(of check: PushNameCheck, name: String) -> NSAttributedString {
        let small = DesignTokens.Text.small.nsFont
        let red = Theme.Color.statusError
        let text = RichText()
        switch check {
        case .takenLocally(_, let project), .takenOnOrigin(_, let project):
            let kind = if case .takenLocally = check { "is already a local branch" } else { "is already on origin" }
            text.add("Taken: ", small, red)
                .add(name, ReviewType.mono12, red)
                .add(" " + kind + PushNameCheck.place(project), small, red)
        default:
            text.add(check.problem(for: name) ?? "", small, red)
        }
        return text.value
    }

    private var lineHeight: CGFloat { DesignTokens.Text.small.lineHeight }

    /// Where the text starts, after the dot.
    private var textX: CGFloat { Metrics.dotMedium + DesignTokens.Space.s6 }

    /// The height the line needs at `width`: one line, or the wrapped sentence.
    func height(forWidth width: CGFloat) -> CGFloat {
        sentenceLabel.isHidden ? lineHeight : max(lineHeight, sentenceLabel.fittingHeight(width: width - textX))
    }

    override func layout() {
        super.layout()
        let size = Metrics.dotMedium
        dot.frame = NSRect(x: 0, y: (lineHeight - size) / 2, width: size, height: size)
        let problemWidth = min(problemLabel.fittingWidth, bounds.width - textX)
        place(problemLabel, x: textX, top: 0, height: lineHeight, width: problemWidth)
        sentenceLabel.frame = NSRect(
            x: textX,
            y: 0,
            width: bounds.width - textX,
            height: sentenceLabel.fittingHeight(width: bounds.width - textX)
        )
        let linkX = textX + problemWidth + DesignTokens.Space.s12
        useFree.frame = NSRect(
            x: linkX,
            y: 0,
            width: min(useFree.intrinsicContentSize.width, max(0, bounds.width - linkX)),
            height: lineHeight
        )
    }
}
