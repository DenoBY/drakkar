import AppKit
import DrakkarCore
import DrakkarModel

extension ContextLevel {
    /// The colour of a share in the status bar and its sample in Settings: the bar's own text, yellow from 50%, red
    /// from 75%.
    var barColor: RGBA {
        switch self {
        case .normal: Theme.Color.textMuted
        case .warning: Theme.Color.statusWaiting
        case .critical: Theme.Color.statusError
        }
    }
}

/// What the window's status bar keeps of the focused agent's usage and its other items at its width.
///
/// The copy's path is cut first, down to its folder (``StatusBarFit/shown(_:width:measure:)``); then the grid and a
/// commit's file go; then the usage folds one step at a time (``UsageFold``). The shares of the context and the limits never
/// go.
struct UsageBarFit: Equatable {
    var showsDetails = true
    var fold = UsageFold.none

    /// Folds the bar.
    ///
    /// - Parameters:
    ///   - available: The room between the bar's paddings.
    ///   - left: The narrowest the left side gets: the copy's path at its shortest and the branch, each with its gap.
    ///   - details: The grid, a commit's file and hash, each with its gap.
    ///   - usage: The usage's width at a fold, with its gap.
    /// - Returns: The first step at which the bar fits, or the last one.
    static func fit(
        available: CGFloat,
        left: CGFloat,
        details: CGFloat,
        usage: (UsageFold) -> CGFloat
    ) -> UsageBarFit {
        var fit = UsageBarFit()
        func fits() -> Bool {
            left + (fit.showsDetails ? details : 0) + usage(fit.fold) <= available
        }
        guard !fits() else { return fit }
        fit.showsDetails = false
        for fold in UsageFold.allCases {
            fit.fold = fold
            if fits() { break }
        }
        return fit
    }
}

extension UsageText {
    /// The usage as the status bar draws it: mono small, the shares in their colours.
    static func attributed(_ pieces: [UsagePiece], font: NSFont) -> NSAttributedString {
        let text = NSMutableAttributedString()
        for piece in pieces {
            text.append(
                NSAttributedString(
                    string: piece.text,
                    attributes: [.font: font, .foregroundColor: piece.level.barColor.nsColor]
                )
            )
        }
        return text
    }
}
