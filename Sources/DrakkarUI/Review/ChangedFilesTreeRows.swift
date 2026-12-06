import AppKit
import DrakkarCore
import DrakkarState

/// A line of text on a row of a ``ChangedFilesTree``, in one of the row's fonts.
struct TreeRowText {
    /// The font a text is drawn in: one ``TextStamp`` each.
    enum Font {
        /// A folder's or a project's name.
        case folder
        /// A file's name.
        case row
        /// Counts, notes and `vs <base>`.
        case mono
        /// `UNVERSIONED`.
        case caps
        /// A project's `+a −d`, in a body label with mono runs.
        case body
    }

    let font: Font
    /// The text with its own attributes, or `nil` for plain text in ``color``.
    let attributed: NSAttributedString?
    let plain: String
    let color: RGBA

    init(_ text: String, _ font: Font, _ color: RGBA) {
        self.font = font
        plain = text
        self.color = color
        attributed = nil
    }

    init(_ text: NSAttributedString, _ font: Font) {
        self.font = font
        plain = text.string
        color = Theme.Color.textBody
        attributed = text
    }
}

/// How a row of a ``ChangedFilesTree`` is drawn and read to VoiceOver: a folder, the UNVERSIONED group, a project
/// or a file.
final class TreeRowLook {
    /// What an agent file's row says in place of `+a −d`.
    enum Mark {
        case counts
        /// Not carried: the base changed the same lines.
        case conflict
        /// A side could not read it: what changed is unknown, so the name is grey.
        case unreadable

        init(_ path: String, conflicts: Set<String>, unreadable: Set<String>) {
            if unreadable.contains(path) {
                self = .unreadable
            } else if conflicts.contains(path) {
                self = .conflict
            } else {
                self = .counts
            }
        }
    }

    enum Kind {
        /// A folder: chevron, folder icon, name, notes and the count of changed files in it.
        case folder
        /// UNVERSIONED: chevron, caps title and how many files are in it.
        case group
        /// A project of a copy of several repositories: chevron, folder icon, name, `vs <base> ▾`, notes, `+a −d`;
        /// inside UNVERSIONED without the base and the counts.
        case project
        /// A file: its icon, name in the colour of its change, the pencil of a note draft, notes, `+a −d`.
        case file
    }

    /// The widths the texts need on one line, measured when the row is first drawn.
    struct Widths {
        var name: CGFloat = 0
        var count: CGFloat = 0
        var notes: CGFloat = 0
        var stat: CGFloat = 0
        var base: CGFloat = 0
    }

    let kind: Kind
    var depth: Int
    /// Open or closed, for a row that folds; `nil` for a file.
    let folds: Bool?
    let name: TreeRowText
    /// A folder's count of files, or the group's.
    let count: TreeRowText?
    let notes: TreeRowText?
    /// A file's or a project's `+a −d`, or what a file's row says in its place.
    let stat: TreeRowText?
    /// `vs main` of a project with a base.
    let base: String?
    /// The tooltip of ``base``.
    let baseHint: String?
    /// A file's type icon, or the plain outline of a deleted one.
    let icon: FileIconContent?
    /// The hint of the pencil of a note draft.
    let draft: String?
    /// What VoiceOver reads first: the path, `path · modified`, `Unversioned files`.
    let label: String
    /// What VoiceOver reads after the label.
    let value: String?
    /// The row's tooltip, as a deleted file's.
    let toolTip: String?
    var widths: Widths?

    private init(
        kind: Kind,
        depth: Int,
        folds: Bool?,
        name: TreeRowText,
        count: TreeRowText? = nil,
        notes: TreeRowText? = nil,
        stat: TreeRowText? = nil,
        base: String? = nil,
        baseHint: String? = nil,
        icon: FileIconContent? = nil,
        draft: String? = nil,
        label: String,
        value: String?,
        toolTip: String? = nil
    ) {
        self.kind = kind
        self.depth = depth
        self.folds = folds
        self.name = name
        self.count = count
        self.notes = notes
        self.stat = stat
        self.base = base
        self.baseHint = baseHint
        self.icon = icon
        self.draft = draft
        self.label = label
        self.value = value
        self.toolTip = toolTip
    }

    private static func notes(_ count: Int) -> TreeRowText? {
        count > 0 ? TreeRowText("● \(count)", .mono, Theme.Color.accentText) : nil
    }

    /// An open folding row leaves its notes to the files listed under it, which show them already.
    private static func notes(_ count: Int, open: Bool) -> TreeRowText? {
        open ? nil : notes(count)
    }

    private static func spoken(_ parts: [String?]) -> String? {
        let said = parts.compactMap { $0 }.filter { !$0.isEmpty }
        return said.isEmpty ? nil : said.joined(separator: ", ")
    }

    private static func spokenNotes(_ count: Int) -> String? {
        count > 0 ? ReviewNaming.plural(count, "note", "notes") : nil
    }

    /// The row of a folder `row`; `count` is `nil` where folders do not count their files.
    static func folder(_ row: ReviewTreeRow, count: Int?, notes: Int, open: Bool) -> TreeRowLook {
        let (name, depth) = if case .folder(_, let name, let depth, _, _) = row { (name, depth) } else { (row.path, 0) }
        return TreeRowLook(
            kind: .folder,
            depth: depth,
            folds: open,
            name: TreeRowText(name, .folder, Theme.Color.textPrimary),
            count: count.map { TreeRowText("\($0)", .mono, Theme.Color.textMuted) },
            notes: Self.notes(notes, open: open),
            label: row.path,
            value: spoken([
                open ? "open" : "closed", count.map { ReviewNaming.plural($0, "file", "files") }, spokenNotes(notes),
            ])
        )
    }

    static func group(count: Int, depth: Int, open: Bool) -> TreeRowLook {
        TreeRowLook(
            kind: .group,
            depth: depth,
            folds: open,
            name: TreeRowText("UNVERSIONED", .caps, Theme.Color.textMuted),
            count: TreeRowText(ReviewNaming.plural(count, "file", "files"), .mono, Theme.Color.textMuted),
            label: "Unversioned files",
            value: open ? "open" : "closed"
        )
    }

    static func project(
        _ project: ReviewTreeProject,
        additions: Int,
        deletions: Int,
        notes: Int,
        open: Bool
    ) -> TreeRowLook {
        let stat = RichText.counts(additions, deletions, font: DesignTokens.Text.monoSmall.nsFont).value
        return TreeRowLook(
            kind: .project,
            depth: 0,
            folds: open,
            name: TreeRowText(project.name, .folder, Theme.Color.textPrimary),
            notes: Self.notes(notes, open: open),
            stat: TreeRowText(stat, .body),
            base: project.base.map { "vs \($0)" },
            baseHint: project.base.map { "Compared with \($0): click to pick another base" },
            icon: .folder,
            label: project.name + (project.base.map { " vs \($0)" } ?? ""),
            value: spoken([open ? "open" : "closed", stat.string, spokenNotes(notes)])
        )
    }

    /// The row of a project inside the UNVERSIONED group of a copy of several, `depth` levels down: its name and
    /// notes, without a base or counts, which belong to tracked files.
    static func unversionedProject(_ project: ReviewTreeProject, depth: Int, notes: Int, open: Bool) -> TreeRowLook {
        TreeRowLook(
            kind: .project,
            depth: depth,
            folds: open,
            name: TreeRowText(project.name, .folder, Theme.Color.textPrimary),
            notes: Self.notes(notes, open: open),
            icon: .folder,
            label: "Unversioned files in \(project.name)",
            value: spoken([open ? "open" : "closed", spokenNotes(notes)])
        )
    }

    static func file(_ file: ReviewFile, depth: Int, notes: Int, draft: String?, mark: Mark) -> TreeRowLook {
        let stat = stat(of: file, mark: mark)
        let word = mark == .unreadable ? unreadableWord : Self.word(file)
        return TreeRowLook(
            kind: .file,
            depth: depth,
            folds: nil,
            name: name(of: file, mark: mark),
            notes: Self.notes(notes),
            stat: stat,
            icon: GitColors.icon(file.name, kind: file.kind),
            draft: draft,
            label: "\(file.path) · \(word)" + (draft.map { " · \($0)" } ?? ""),
            value: spoken([mark == .unreadable ? nil : stat.plain, spokenNotes(notes)]),
            toolTip: file.deletedHint
        )
    }

    /// A file's name in the colour of its change, a deleted one's struck through; grey when it could not be read.
    private static func name(of file: ReviewFile, mark: Mark) -> TreeRowText {
        if mark == .unreadable { return TreeRowText(file.name, .row, Theme.Color.textMuted) }
        if let struck = GitColors.struckName(file.name, kind: file.kind, font: Typography.row) {
            return TreeRowText(struck, .row)
        }
        return TreeRowText(file.name, .row, GitColors.kind(file.kind))
    }

    private static func stat(of file: ReviewFile, mark: Mark) -> TreeRowText {
        switch mark {
        case .unreadable: return TreeRowText(unreadableWord, .mono, Theme.Color.statusError)
        case .conflict: return TreeRowText("conflict", .mono, Theme.Color.statusError)
        case .counts: break
        }
        if let standIn = file.countsStandIn { return TreeRowText(standIn, .mono, Theme.Color.textMuted) }
        // `+a −d` in green and red, as the counts of the targets and the commit dialog; none for a file whose
        // lines did not change, such as a rename.
        guard file.additions > 0 || file.deletions > 0 else { return TreeRowText("", .mono, Theme.Color.textMuted) }
        return TreeRowText(
            GitFormat.counts(
                additions: file.additions > 0 ? file.additions : nil,
                deletions: file.deletions,
                font: DesignTokens.Text.monoSmall.nsFont
            ),
            .mono
        )
    }

    private static let unreadableWord = "can’t read"

    /// The change in words for VoiceOver, as the Files tree words its marks.
    static func word(_ file: ReviewFile) -> String {
        switch file.kind {
        case .added: "added"
        case .copied: file.oldPath.map { "copied from \($0)" } ?? "copied"
        case .untracked: "not in git"
        case .modified: "modified"
        case .deleted: "deleted"
        case .renamed: file.oldPath.map { "renamed from \($0)" } ?? "renamed"
        case .conflicted: "conflicted"
        }
    }
}

/// Draws the rows of a ``ChangedFilesTree``: where each part of a row goes, and where a click on it lands.
final class TreeRowPainter {
    private let folder = TextStamp(font: ReviewType.folder)
    private let row = TextStamp(font: Typography.row)
    private let mono = TextStamp(style: DesignTokens.Text.monoSmall)
    private let caps = TextStamp(style: DesignTokens.Text.labelCaps)
    private let body = TextStamp(font: DesignTokens.Text.body.nsFont)

    private static let gap = DesignTokens.Space.s6

    /// Where a row of `depth` starts: the chevron of a folder, the room for one in front of a file.
    static func rowStart(_ depth: Int) -> CGFloat {
        ReviewMetrics.fileRowPadding + CGFloat(depth) * ReviewMetrics.treeIndent
    }

    /// True when `x`, from the row's left edge, is on the chevron of a row of `depth` or just by it.
    static func isOnChevron(_ x: CGFloat, depth: Int) -> Bool {
        let start = rowStart(depth)
        return x >= start - gap && x <= start + ReviewMetrics.chevron + ReviewMetrics.chevronGap
    }

    private func stamp(_ text: TreeRowText) -> TextStamp {
        let stamp =
            switch text.font {
            case .folder: folder
            case .row: row
            case .mono: mono
            case .caps: caps
            case .body: body
            }
        if let attributed = text.attributed { stamp.set(attributed) } else { stamp.set(text.plain, color: text.color) }
        return stamp
    }

    private func width(_ text: TreeRowText?) -> CGFloat {
        text.map { stamp($0).fittingWidth } ?? 0
    }

    private func widths(_ look: TreeRowLook) -> TreeRowLook.Widths {
        if let widths = look.widths { return widths }
        var widths = TreeRowLook.Widths()
        // The name of a folder or a file takes the room left; a project's is measured.
        if look.kind == .project || look.kind == .group { widths.name = width(look.name) }
        widths.count = width(look.count)
        widths.notes = width(look.notes)
        widths.stat = width(look.stat)
        widths.base = width(look.base.map { TreeRowText($0, .mono, Theme.Color.textMuted) })
        look.widths = widths
        return widths
    }

    /// A part of a row in the row's coordinates.
    private enum Part {
        case chevron(open: Bool, x: CGFloat)
        case icon(FileIconContent, x: CGFloat)
        case text(TreeRowText, x: CGFloat, width: CGFloat)
        case pencil(NSRect)
        /// `vs <base> ▾`: the base and its arrow.
        case base(String, NSRect)
    }

    private func parts(_ look: TreeRowLook, width: CGFloat, height: CGFloat) -> [Part] {
        var x = Self.rowStart(look.depth)
        let widths = widths(look)
        // UNVERSIONED starts where the section's heading does, its chevron at the right: in front, it would read
        // as a folder.
        if look.kind == .group {
            let chevronX = width - ReviewMetrics.fileRowTrailing - ReviewMetrics.chevron
            let chevron = look.folds.map { [Part.chevron(open: $0, x: chevronX)] } ?? []
            return chevron + groupParts(look, widths, x: x, width: width)
        }
        var parts: [Part] = []
        if let open = look.folds { parts.append(.chevron(open: open, x: x)) }
        x += ReviewMetrics.chevron + ReviewMetrics.chevronGap
        parts.append(.icon(look.icon ?? .folder, x: x))
        x += FileIcon.slot + FileIcon.nameGap
        switch look.kind {
        case .folder: parts += folderParts(look, widths, x: x, width: width)
        case .project: parts += projectParts(look, widths, x: x, width: width, height: height)
        case .file: parts += fileParts(look, widths, x: x, width: width, height: height)
        case .group: break
        }
        return parts
    }

    /// The name, then the count of files and the notes at the right.
    private func folderParts(_ look: TreeRowLook, _ widths: TreeRowLook.Widths, x: CGFloat, width: CGFloat) -> [Part] {
        var parts: [Part] = []
        var right = width - ReviewMetrics.fileRowTrailing
        if let count = look.count {
            right -= widths.count
            parts.append(.text(count, x: right, width: widths.count))
        }
        if let notes = look.notes {
            right -= (look.count == nil ? 0 : Self.gap) + widths.notes
            parts.append(.text(notes, x: right, width: widths.notes))
        }
        parts.append(.text(look.name, x: x, width: max(0, right - Self.gap - x)))
        return parts
    }

    /// `UNVERSIONED` and how many files before the chevron at the right, the title cut first.
    private func groupParts(_ look: TreeRowLook, _ widths: TreeRowLook.Widths, x: CGFloat, width: CGFloat) -> [Part] {
        let right = width - ReviewMetrics.fileRowTrailing - ReviewMetrics.chevron - Self.gap
        let titleWidth = min(widths.name, max(0, right - x - DesignTokens.Space.s8 - widths.count))
        var parts: [Part] = [.text(look.name, x: x, width: titleWidth)]
        if let count = look.count {
            parts.append(.text(count, x: x + titleWidth + DesignTokens.Space.s8, width: widths.count))
        }
        return parts
    }

    /// `+a −d` and the notes at the right, the name and `vs <base> ▾` after it in the room left.
    private func projectParts(
        _ look: TreeRowLook,
        _ widths: TreeRowLook.Widths,
        x start: CGFloat,
        width: CGFloat,
        height: CGFloat
    ) -> [Part] {
        let gap = Self.gap
        var parts: [Part] = []
        var right = width - ReviewMetrics.fileRowTrailing - widths.stat
        if let stat = look.stat { parts.append(.text(stat, x: right, width: widths.stat)) }
        if let notes = look.notes {
            right -= gap + widths.notes
            parts.append(.text(notes, x: right, width: widths.notes))
        }
        let nameWidth = min(widths.name, max(0, right - gap - start))
        parts.append(.text(look.name, x: start, width: nameWidth))
        let x = start + nameWidth + gap
        guard let base = look.base else { return parts }
        let baseWidth = min(widths.base + DesignTokens.Space.s4 + ReviewMetrics.chevron, max(0, right - gap - x))
        guard baseWidth > 0 else { return parts }
        let baseHeight = max(Self.monoLineHeight, ReviewMetrics.chevron)
        parts.append(.base(base, NSRect(x: x, y: (height - baseHeight) / 2, width: baseWidth, height: baseHeight)))
        return parts
    }

    /// `+a −d`, the notes and the pencil of a draft at the right, the name in the room left.
    private func fileParts(
        _ look: TreeRowLook,
        _ widths: TreeRowLook.Widths,
        x: CGFloat,
        width: CGFloat,
        height: CGFloat
    ) -> [Part] {
        let gap = Self.gap
        var parts: [Part] = []
        var right = width - ReviewMetrics.fileRowTrailing - widths.stat
        if let stat = look.stat { parts.append(.text(stat, x: right, width: widths.stat)) }
        if let notes = look.notes {
            right -= gap + widths.notes
            parts.append(.text(notes, x: right, width: widths.notes))
        }
        if look.draft != nil {
            let side = ReviewMetrics.draftIcon
            right -= gap + side
            parts.append(.pencil(NSRect(x: right, y: (height - side) / 2, width: side, height: side)))
        }
        parts.append(.text(look.name, x: x, width: max(0, right - gap - x)))
        return parts
    }

    /// The height of a line of `vs <base>`, which its box takes.
    private static let monoLineHeight = TextLabel("vs", style: DesignTokens.Text.monoSmall).fittingSize.height

    /// Draws `look` in `rect` of `view`.
    func draw(_ look: TreeRowLook, in rect: NSRect, on view: NSView) {
        let height = rect.height
        for part in parts(look, width: rect.width, height: height) {
            switch part {
            case .chevron(let open, let x):
                let side = ReviewMetrics.chevron
                IconView.draw(
                    open ? .chevronDown : .chevronRight,
                    color: Theme.Color.textMuted,
                    in: NSRect(x: rect.minX + x, y: rect.minY + (height - side) / 2, width: side, height: side)
                )
            case .icon(let content, let x):
                let side = FileIcon.slot
                FileIcon.draw(
                    content,
                    in: NSRect(x: rect.minX + x, y: rect.minY + (height - side) / 2, width: side, height: side),
                    outlineSize: ReviewMetrics.treeIcon,
                    outlineColor: Theme.Color.textMuted
                )
            case .text(let text, let x, let width):
                stamp(text).draw(x: rect.minX + x, top: rect.minY, height: height, width: width, in: view)
            case .pencil(let frame):
                IconView.draw(.pencil, color: Theme.Color.accentText, in: frame.offsetBy(dx: rect.minX, dy: rect.minY))
            case .base(let base, let frame):
                let box = frame.offsetBy(dx: rect.minX, dy: rect.minY)
                let side = ReviewMetrics.chevron
                let arrowX = box.width - side
                stamp(TreeRowText(base, .mono, Theme.Color.textMuted))
                    .draw(
                        x: box.minX,
                        top: box.minY,
                        height: box.height,
                        width: max(0, arrowX - DesignTokens.Space.s4),
                        in: view
                    )
                IconView.draw(
                    .chevronDown,
                    color: Theme.Color.textMuted,
                    in: NSRect(x: box.minX + arrowX, y: box.minY + (box.height - side) / 2, width: side, height: side)
                )
            }
        }
    }

    /// Where `vs <base> ▾` of a project row in `rect` is, `nil` when the row has none or no room for it.
    func baseRect(_ look: TreeRowLook, in rect: NSRect) -> NSRect? {
        guard look.base != nil else { return nil }
        for case .base(_, let frame) in parts(look, width: rect.width, height: rect.height) {
            return frame.offsetBy(dx: rect.minX, dy: rect.minY)
        }
        return nil
    }

    /// Where the pencil of a note draft is on a file row in `rect`.
    private func pencilRect(_ look: TreeRowLook, in rect: NSRect) -> NSRect? {
        guard look.draft != nil else { return nil }
        for case .pencil(let frame) in parts(look, width: rect.width, height: rect.height) {
            return frame.offsetBy(dx: rect.minX, dy: rect.minY)
        }
        return nil
    }

    /// The rectangles that have a tooltip: a deleted file's row, the pencil of a draft, `vs <base> ▾`.
    func toolTipRects(_ looks: [TreeRowLook], rect: (Int) -> NSRect) -> [NSRect] {
        var rects: [NSRect] = []
        for (index, look) in looks.enumerated() {
            let row = rect(index)
            if look.toolTip != nil { rects.append(row) }
            if let pencil = pencilRect(look, in: row) { rects.append(pencil) }
            if look.baseHint != nil, let base = baseRect(look, in: row) { rects.append(base) }
        }
        return rects
    }

    /// The tooltip at `point` of a row in `rect`: of the pencil or the base under it, else the row's.
    func toolTip(_ look: TreeRowLook, at point: NSPoint, in rect: NSRect) -> String? {
        if let pencil = pencilRect(look, in: rect), pencil.contains(point) { return look.draft }
        if let base = baseRect(look, in: rect), base.contains(point) { return look.baseHint }
        return look.toolTip
    }
}
