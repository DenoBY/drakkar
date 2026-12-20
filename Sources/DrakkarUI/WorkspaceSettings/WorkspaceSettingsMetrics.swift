import DrakkarCore
import SwiftUI

/// Sizes of Workspace settings: a 470-wide card, title row 44 tall, fields of a part 14 apart, Committed select
/// 120×26, fields `padding: 7px 10px` with 19-point lines, copy rows 28 tall; its mode segments 18 tall in a 1-point
/// inset track.
///
/// The card is 880 wide in two columns, FILES and COMMANDS 340 wide, while the window holds it.
package enum WorkspaceSettingsMetrics {
    static let width = Scale.length(470)
    /// The wide card: the copy list at the left, a divider, the column of the machine's settings at the right.
    static let wideWidth = Scale.length(880)
    static let machineColumnWidth = Scale.length(340)
    static let titleHeight: CGFloat = DesignTokens.Size.s44
    /// Between the fields of a part.
    static let fieldGap: CGFloat = DesignTokens.Space.s14
    static let footerPadding: CGFloat = DesignTokens.Space.s14
    static let sharingWidth = Scale.length(120)
    static let sharingHeight: CGFloat = DesignTokens.Size.s26
    static let fieldInsets = EdgeInsets(
        top: DesignTokens.Space.s7,
        leading: DesignTokens.Space.s10,
        bottom: DesignTokens.Space.s7,
        trailing: DesignTokens.Space.s10
    )
    static let fieldLine = Scale.length(19)
    /// Setup, full setup and teardown start one line tall and grow with their text.
    static let fieldMinHeight: CGFloat = DesignTokens.Size.s28
    static let copyRowHeight: CGFloat = DesignTokens.Size.s28
    static let copyRowInsets = EdgeInsets(
        top: Scale.length(0),
        leading: DesignTokens.Space.s10,
        bottom: Scale.length(0),
        trailing: DesignTokens.Space.s8
    )
    static let copyClose: CGFloat = 11
    /// The warning under a synced line git sees: `padding: 0 8px 7px 10px`, a 13-point icon.
    static let visibleBottom: CGFloat = DesignTokens.Space.s7
    static let visibleIcon: CGFloat = 13
    /// `copy | sync` of a copy line: segments 18 tall, `padding: 0 7px`.
    static let modeHeight: CGFloat = DesignTokens.Size.s18
    static let modePadding: CGFloat = DesignTokens.Space.s7
    /// The segments sit this far inside the control's border.
    static let modeInset: CGFloat = 1
    /// The menu of Add file or folder.
    static let addMenuWidth = Scale.length(280)
    static let addIcon: CGFloat = 12
    static let portsIcon: CGFloat = 13
    static let buttonHeight: CGFloat = DesignTokens.Size.s30
    static let buttonPadding: CGFloat = DesignTokens.Space.s14
    /// The card keeps this much of the window free around it.
    static let windowMargin: CGFloat = 64
    /// "Move settings to the project?" and "Move settings back to this Mac?" over the card.
    static let moveWidth = Scale.length(420)
    /// The menu of a Teardown failed row.
    static let teardownMenuWidth = Scale.length(220)
    /// The project list in the title: as wide as its choice up to 290, its open list 300 wide.
    static let projectPickerWidth = Scale.length(290)
    static let projectListWidth = Scale.length(300)
    /// The machine list in the head of the machine's part: as wide as its choice up to 180, its open list 220 wide.
    static let machinePickerWidth = Scale.length(180)
    static let machineListWidth = Scale.length(220)
    /// The parts of the card: the machine's settings, `padding: 12px 16px 16px`, under `MACHINE` with the select on
    /// several machines; the copy list 10 under `ALL MACHINES` there; each head 28 tall.
    static let machinePartInsets = EdgeInsets(
        top: DesignTokens.Space.s12,
        leading: DesignTokens.Space.s16,
        bottom: DesignTokens.Space.s16,
        trailing: DesignTokens.Space.s16
    )
    static let sharedPartSpacing: CGFloat = DesignTokens.Space.s10
    static let partHeadHeight: CGFloat = DesignTokens.Size.s28
    /// The copy list in its column or over the machine's settings: `padding: 12px 16px 16px`.
    static let filesPartInsets = EdgeInsets(
        top: DesignTokens.Space.s12,
        leading: DesignTokens.Space.s16,
        bottom: DesignTokens.Space.s16,
        trailing: DesignTokens.Space.s16
    )
    /// ⓘ beside a field's name: a 16 square, its help 320 wide.
    static let infoSide: CGFloat = DesignTokens.Size.s16
    static let infoWidth = Scale.length(320)
    /// The menu of Send of a line, and the chevron of Send ▾ that opens it.
    static let sendMenuWidth = Scale.length(240)
    /// The widest it grows to show an item whole with the note at its right: `nothing to share`.
    static let sendMenuMaxWidth = Scale.length(360)
    /// A press moves this far before a line follows the pointer; its copy stands this far right of the pointer.
    static let dragThreshold: CGFloat = 4
    static let ghostOffset: CGFloat = DesignTokens.Space.s10
    /// A line inside the folder of another line stands this far in under it, as the Files tree's steps.
    package static let treeIndent = FilesMetrics.treeIndent
}
