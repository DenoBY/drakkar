import AppKit
import DrakkarCore

/// Interface icons: SVG paths on a 24-point grid, drawn as strokes; a solid one is filled.
package enum Icon: Sendable, CaseIterable {
    case splitRight, splitDown, plus, minus, chevronDown, chevronRight, terminal, search, more
    case folder, folderOpen, file, branch, star, commit, sessions, workspaces, review, close, merge, push
    case currentBranch, currentBranchFavourite
    case pencil, reveal, copy, trash, update, tag, at, newFile, link, code, note, check, rollback, closeOthers
    /// Two arrows chasing round a circle: Fetch and refresh of the Git log; turns on its centre while it runs.
    case refresh
    /// A trunk and a branch whose commits move to its top: Rebase of a branch's menu, beside ``merge``.
    case rebase
    /// Two cherries on their stems and a leaf: Cherry-pick of a commit's menu in the Git log.
    case cherryPick
    case locate, expandAll, collapseAll, moveToNewTab, moveToTab, swap, markdownEditor, preview
    case eye, eyeOff, lock, symlink, gear, worktree, unlock, warning, info, noLineBreak, magicWand
    case backlog, label, chevronLeft, chevronUp, bell, scratch, inbox, replace, alert
    /// The ✓ in the box of a Sessions filter, longer than ``check``.
    case tick
    case archive, play, stop, question, list, ring
    /// A speech bubble with a question mark: the Ask button of the right rail.
    case ask
    /// The sort arrows of a table's header.
    case arrowUp, arrowDown
    /// Machines: a server rack and this Mac.
    case server, mac
    /// A key: the key a server signs in to its hostings with.
    case key
    /// What Drakkar keeps of a project: its tabs, Backlog, notes and settings.
    case database

    /// SVG path data on the 24×24 grid.
    package var pathData: String {
        switch self {
        case .splitRight: Self.frame + "M12 4v16"
        case .splitDown: Self.frame + "M3 12h18"
        case .plus: "M12 5v14M5 12h14"
        case .minus: "M5 12h14"
        case .chevronDown: "m6 9 6 6 6-6"
        case .inbox: "M3 13h5l1.5 3h5L16 13h5M5.5 5h13L21 13v5a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-5z"
        case .chevronRight: "m9 6 6 6-6 6"
        case .chevronLeft: "m15 6-6 6 6 6"
        case .chevronUp: "m6 15 6-6 6 6"
        case .tick: "m5 12 5 5 9-10"
        case .replace: "M4 7h11a4 4 0 0 1 0 8H8M11 12l-3 3 3 3"
        case .alert: "M21 12a9 9 0 1 1-18 0 9 9 0 0 1 18 0zM12 7v6M12 16.5v.5"
        case .terminal: "m5 8 4 4-4 4M12 16h7"
        case .search: "M18 11a7 7 0 1 1-14 0 7 7 0 0 1 14 0zm2 9-3.5-3.5"
        case .more: "M5 12h.01M12 12h.01M19 12h.01"
        case .folder: "M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"
        case .folderOpen: "M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v1M3 7v10a2 2 0 0 0 2 2h12l4-8H8l-3 8"
        case .file: "M14 3H7a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2V8zM14 3v5h5"
        case .branch: "M6 3v12M21 6a3 3 0 1 1-6 0 3 3 0 0 1 6 0M9 18a3 3 0 1 1-6 0 3 3 0 0 1 6 0M18 9a9 9 0 0 1-9 9"
        // A price tag turned 45°, its hole at the top right: the top and right edges sit on pixel
        // centres at 14 points.
        case .currentBranch: Self.priceTag + "M16.771 9.429a2.2 2.2 0 1 1-4.4 0 2.2 2.2 0 0 1 4.4 0z"
        case .backlog: "M3.5 6.5 5 8l3-3.5M11 7h10M11 12.5h10M11 18h10M4.5 12.5h2M4.5 18h2"
        case .scratch:
            "M6 3h12a2 2 0 0 1 2 2v14a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2z"
                + "M8 10c1.2-1.6 2.6-1.6 4 0s2.8 1.6 4 0M8 16h5"
        case .label: Self.priceTag + "M16.771 9.429a2.2 2.2 0 1 1-4.4 0 2.2 2.2 0 0 1 4.4 0z"
        case .currentBranchFavourite:
            Self.priceTag + "M18.471 9.429A3.9 3.9 0 1 0 10.671 9.429A3.9 3.9 0 1 0 18.471 9.429z"
        case .star: "m12 3 2.8 5.7 6.2.9-4.5 4.4 1 6.2L12 17.3 6.5 20.2l1-6.2L3 9.6l6.2-.9z"
        case .commit: "M3 12h6M15 12h6M12 9a3 3 0 1 1 0 6 3 3 0 0 1 0-6z"
        case .sessions: "M21 12a8 8 0 0 1-11.6 7.1L4 20l1-4.6A8 8 0 1 1 21 12z"
        case .workspaces: "m12 3 9 5-9 5-9-5 9-5ZM3 13l9 5 9-5"
        // A file with a plus over a minus (Lucide `file-diff`, ISC, notice in `Licenses/lucide-ISC.txt`): its changes,
        // not a pull request.
        case .review:
            "M6 22a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h8a2.4 2.4 0 0 1 1.704.706l3.588 3.588A2.4 2.4 0 0 1 20 8v12a2 2 0 0 1-2 2z"
                + "M9 10h6M12 13V7M9 17h6"
        case .close: "M6 6l12 12M18 6 6 18"
        case .merge: "M6 3v18M6 8a7 7 0 0 0 7 7h5M15 12l3 3-3 3"
        case .rebase: "M6 3v18M18 21v-7a5 5 0 0 0-5-5H9M12 6 9 9l3 3"
        case .cherryPick:
            "M10 17a3.5 3.5 0 1 1-7 0 3.5 3.5 0 0 1 7 0M21 15a3.5 3.5 0 1 1-7 0 3.5 3.5 0 0 1 7 0M6.5 13.5C7.5 9 10 5.5 14 3.5"
                + "M17.5 11.5c0-3.5-1.2-6-3.5-8M14 3.5c2-1.6 4.6-1.6 6.5-.2-1.8 1.8-4.5 1.8-6.5.2z"
        case .push: "M12 20V8M6 14l6-6 6 6M4 4h16"
        case .pencil: "M4 20h4L19 9l-4-4L4 16zM14 6l4 4"
        case .reveal: "M14 4h6v6M20 4l-9 9M18 14v5a1 1 0 0 1-1 1H5a1 1 0 0 1-1-1V7a1 1 0 0 1 1-1h5"
        case .copy: "M9 9h11v11H9zM5 15H4V4h11v1"
        // The tabs behind, the × on the stack: Close other tabs.
        case .closeOthers: "M9 9h11v11H9zM5 15H4V4h11v1M12.5 12.5l4 4M16.5 12.5l-4 4"
        case .trash: "M4 7h16M9 7V4h6v3M6 7l1 13h10l1-13"
        case .update: "M12 4v12M6 10l6 6 6-6M4 20h16"
        // The same turned half round, so it spins evenly.
        case .refresh: "M4 12a8 8 0 0 1 14.93-4M19 3.5V8h-4.5M20 12a8 8 0 0 1-14.93 4M5 20.5V16h4.5"
        case .tag: "M20 12l-8 8-9-9V3h8z"
        case .at: "M16 12a4 4 0 1 1-8 0 4 4 0 0 1 8 0zM16 12v1.5a2.5 2.5 0 0 0 5 0V12a9 9 0 1 0-3.5 7.1"
        case .newFile: "M14 3H7a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2V8zM14 3v5h5M12 11v6M9 14h6"
        case .link:
            "M10 14a4 4 0 0 0 5.66 0l3-3a4 4 0 0 0-5.66-5.66l-1 1M14 10a4 4 0 0 0-5.66 0l-3 3a4 4 0 0 0 5.66 5.66l1-1"
        case .code: "m8 8-4 4 4 4M16 8l4 4-4 4"
        case .note: "M4 5h16v11H9l-5 4z"
        case .check: "M5 12.5l4.5 4.5L19 7.5"
        case .rollback: "M9 14 4 9l5-5M4 9h11a5 5 0 0 1 0 10h-4"
        // A filled centre dot of radius 1.6: a 0.7 circle under the 1.8 stroke covers the same disc.
        case .locate:
            "M18 12a6 6 0 1 1-12 0 6 6 0 0 1 12 0zM12 2.5V6M12 18v3.5M2.5 12H6M18 12h3.5"
                + "M12.7 12a.7.7 0 1 1-1.4 0 .7.7 0 0 1 1.4 0z"
        case .expandAll: "m7 9.5 5-5 5 5M7 14.5l5 5 5-5"
        case .collapseAll: "m7 4.5 5 5 5-5M7 19.5l5-5 5 5"
        case .moveToNewTab: "M14 3h7v7M21 3l-9 9M19 14v5a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V7a2 2 0 0 1 2-2h5"
        case .moveToTab:
            "M4 6a2 2 0 0 1 2-2h12a2 2 0 0 1 2 2v12a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2z" + "M4 9h16M9 15h6M13 12l3 3-3 3"
        case .swap: "M7 4 3 8l4 4M3 8h14M17 20l4-4-4-4M21 16H7"
        case .markdownEditor: Self.frame + "M7 9h10M7 12h10M7 15h6"
        case .preview: "M2 12s3.6-7 10-7 10 7 10 7-3.6 7-10 7S2 12 2 12zM12 9.5a2.5 2.5 0 1 1 0 5 2.5 2.5 0 0 1 0-5z"
        // Lucide `eye` and `eye-off` (ISC, notice in `Licenses/lucide-ISC.txt`).
        case .eye:
            "M2.062 12.348a1 1 0 0 1 0-.696 10.75 10.75 0 0 1 19.876 0 1 1 0 0 1 0 .696 10.75 10.75 0 0 1-19.876 0"
                + "M15 12a3 3 0 1 1-6 0 3 3 0 0 1 6 0z"
        case .eyeOff:
            "M10.733 5.076a10.744 10.744 0 0 1 11.205 6.575 1 1 0 0 1 0 .696 10.747 10.747 0 0 1-1.444 2.49"
                + "M14.084 14.158a3 3 0 0 1-4.242-4.242"
                + "M17.479 17.499a10.75 10.75 0 0 1-15.417-5.151 1 1 0 0 1 0-.696 10.75 10.75 0 0 1 4.446-5.143"
                + "M2 2l20 20"
        case .lock: "M7 11V8a5 5 0 0 1 10 0v3M5 11h14v10H5z"
        case .symlink: "M7 17 17 7M9 7h8v8"
        // Feather `settings` with rounded numbers (MIT, notice in `Licenses/feather-MIT.txt`).
        case .gear:
            "M15 12a3 3 0 1 1-6 0 3 3 0 0 1 6 0z"
                + "M19.4 15a1.7 1.7 0 0 0 .3 1.8l.1.1a2 2 0 1 1-2.8 2.8l-.1-.1a1.7 1.7 0 0 0-1.8-.3 1.7 1.7 0 0 0-1 1.5V21"
                + "a2 2 0 1 1-4 0v-.1a1.7 1.7 0 0 0-1.1-1.5 1.7 1.7 0 0 0-1.8.3l-.1.1a2 2 0 1 1-2.8-2.8l.1-.1"
                + "a1.7 1.7 0 0 0 .3-1.8 1.7 1.7 0 0 0-1.5-1H3a2 2 0 1 1 0-4h.1a1.7 1.7 0 0 0 1.5-1.1 1.7 1.7 0 0 0-.3-1.8"
                + "l-.1-.1a2 2 0 1 1 2.8-2.8l.1.1a1.7 1.7 0 0 0 1.8.3H9a1.7 1.7 0 0 0 1-1.5V3a2 2 0 1 1 4 0v.1"
                + "a1.7 1.7 0 0 0 1 1.5 1.7 1.7 0 0 0 1.8-.3l.1-.1a2 2 0 1 1 2.8 2.8l-.1.1a1.7 1.7 0 0 0-.3 1.8V9"
                + "a1.7 1.7 0 0 0 1.5 1H21a2 2 0 1 1 0 4h-.1a1.7 1.7 0 0 0-1.5 1z"
        case .worktree:
            "M8 5a2 2 0 1 1-4 0 2 2 0 0 1 4 0M20 5a2 2 0 1 1-4 0 2 2 0 0 1 4 0M14 19a2 2 0 1 1-4 0 2 2 0 0 1 4 0"
                + "M6 7v1a4 4 0 0 0 4 4h4a4 4 0 0 0 4-4V7M12 12v5"
        case .unlock: "M6 11h12v9H6zM9 11V8a3 3 0 0 1 5.8-1"
        case .warning: "M12 4 2.5 20h19zM12 10v4M12 17v.5"
        case .info: "M12 8v4M12 16v.5M3 12a9 9 0 1 0 18 0 9 9 0 0 0-18 0"
        // ⏎ struck through: a line with no line break after it.
        case .noLineBreak: "M9 10 4 15l5 5M20 4v7a4 4 0 0 1-4 4H4M3 3l18 18"
        case .bell: "M6 9.5a6 6 0 0 1 12 0c0 4.6 1.3 6.9 2.4 8H3.6C4.7 16.4 6 14.1 6 9.5ZM10 20.6a2.3 2.3 0 0 0 4 0"
        case .archive: "M3 4h18v4H3zM5 8v11a1 1 0 0 0 1 1h12a1 1 0 0 0 1-1V8M10 12h4"
        case .play: "M8 5.5v13l10.5-6.5z"
        case .stop: "M7 7h10v10H7z"
        case .question:
            "M12 21a9 9 0 1 0 0-18 9 9 0 0 0 0 18zM9.5 9.2a2.6 2.6 0 0 1 5 .9c0 1.7-2.5 2.2-2.5 3.9M12 17h.01"
        case .ask:
            "M7.5 17H5a2 2 0 0 1-2-2V6a2 2 0 0 1 2-2h14a2 2 0 0 1 2 2v9a2 2 0 0 1-2 2h-6.5l-5 4zM9.8 8.9a2.3 2.3 0 0 1 "
                + "4.4.9c0 1.5-2.2 1.7-2.2 3.1M12 14.9v.01"
        case .list: "M8 6h13M8 12h13M8 18h13M3.5 6h.01M3.5 12h.01M3.5 18h.01"
        case .ring: "M12 18a6 6 0 1 0 0-12 6 6 0 0 0 0 12z"
        case .arrowUp: "M12 19V5M6 11l6-6 6 6"
        case .arrowDown: "M12 5v14M6 13l6 6 6-6"
        case .server:
            "M5 4h14a2 2 0 0 1 2 2v2a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V6a2 2 0 0 1 2-2zM5 14h14a2 2 0 0 1 2 2v2a2 2 0 0 1-2 2H5"
                + "a2 2 0 0 1-2-2v-2a2 2 0 0 1 2-2zM7 7h2M7 17h2"
        case .mac: "M6 5h12a2 2 0 0 1 2 2v9H4V7a2 2 0 0 1 2-2zM2 19h20"
        case .key: "M12 15a4 4 0 1 1-8 0 4 4 0 0 1 8 0zm-1-3 9-9M17 6l3 3M14 9l2 2"
        case .database:
            "M4 6c0-1.7 3.6-3 8-3s8 1.3 8 3-3.6 3-8 3-8-1.3-8-3zM4 6v12c0 1.7 3.6 3 8 3s8-1.3 8-3V6M4 12c0 1.7 3.6 3 8 3s8-1.3 8-3"
        // Material Icons `auto_fix_high` (Apache 2.0, notice in `Licenses/material-design-icons-Apache-2.0.txt`):
        // a wand and three sparks, filled, without a stroke.
        case .magicWand:
            "M7.5 5.6L10 7 8.6 4.5 10 2 7.5 3.4 5 2l1.4 2.5L5 7zm12 9.8L17 14l1.4 2.5L17 19l2.5-1.4L22 19l-1.4-2.5L22 14z"
                + "M22 2l-2.5 1.4L17 2l1.4 2.5L17 7l2.5-1.4L22 7l-1.4-2.5zm-7.63 5.29c-.39-.39-1.02-.39-1.41 0L1.29 18.96"
                + "c-.39.39-.39 1.02 0 1.41l2.34 2.34c.39.39 1.02.39 1.41 0L16.7 11.05c.39-.39.39-1.02 0-1.41l-2.33-2.35z"
                + "m-1.03 5.49l-2.12-2.12 2.44-2.44 2.12 2.12-2.44 2.44z"
        }
    }

    /// Whether the icon is filled with its stroke colour, its holes cut out.
    package var isSolid: Bool { self == .currentBranchFavourite || self == .magicWand }

    /// Stroke width of the icon on the 24-point grid; 0 for a filled shape drawn without a stroke.
    package var strokeWidth: CGFloat {
        switch self {
        case .magicWand: 0
        case .plus, .search, .terminal, .close, .check, .expandAll, .collapseAll, .swap, .eye, .eyeOff: 2
        case .arrowUp, .arrowDown, .tick, .replace, .alert: 2
        case .chevronDown, .chevronRight, .chevronLeft, .chevronUp: 2.4
        case .more, .symlink: 3
        default: Metrics.iconStroke
        }
    }

    /// The parsed path on the 24-point grid, y down.
    package var path: CGPath {
        Self.paths[self] ?? CGMutablePath()
    }

    private static let paths: [Icon: CGPath] = Dictionary(
        uniqueKeysWithValues: allCases.map { ($0, SVGPath.path($0.pathData)) }
    )

    /// The body of the current-branch tags, without the hole.
    private static let priceTag =
        "M11.214 4.286H18.214A1.5 1.5 0 0 1 19.714 5.786V12.786L12.311 20.189A1.5 1.5 0 0 1 10.189 20.189"
        + "L3.811 13.811A1.5 1.5 0 0 1 3.811 11.689z"

    /// `rect x=3 y=4 w=18 h=16 rx=2`, the window outline of the layout icons.
    private static let frame = "M5 4h14a2 2 0 0 1 2 2v12a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V6a2 2 0 0 1 2-2z"
}

/// Draws an ``Icon`` at a given size and colour.
package final class IconView: NSView {
    /// The icon drawn.
    package var icon: Icon {
        didSet { needsDisplay = true }
    }
    /// Stroke colour.
    package var color: RGBA {
        didSet { needsDisplay = true }
    }
    /// Colour to fill the shape with, such as a favourite's star; `nil` for strokes only, which a solid
    /// icon fills with its stroke colour.
    package var fill: RGBA? {
        didSet { needsDisplay = true }
    }
    private let size: CGFloat

    /// Creates an icon `size` points square.
    package init(_ icon: Icon, size: CGFloat, color: RGBA = Theme.Color.textMuted, fill: RGBA? = nil) {
        self.icon = icon
        self.color = color
        self.fill = fill
        self.size = size
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override package var intrinsicContentSize: NSSize {
        NSSize(width: size, height: size)
    }

    override package var isFlipped: Bool { true }

    override package func hitTest(_ point: NSPoint) -> NSView? { nil }

    override package func draw(_ dirtyRect: NSRect) {
        Self.draw(icon, color: color, fill: fill, in: bounds)
    }

    /// Draws `icon` centred in `rect` of the current flipped context, as the view shows it.
    package static func draw(_ icon: Icon, color: RGBA, fill: RGBA? = nil, in rect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let scale = min(rect.width, rect.height) / 24
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: rect.minX + (rect.width - 24 * scale) / 2, y: rect.minY + (rect.height - 24 * scale) / 2)
        context.scaleBy(x: scale, y: scale)
        if let fill = fill ?? (icon.isSolid ? color : nil) {
            context.addPath(icon.path)
            context.setFillColor(fill.nsColor.cgColor)
            context.fillPath(using: .evenOdd)
        }
        guard icon.strokeWidth > 0 else { return }
        context.addPath(icon.path)
        context.setStrokeColor(color.nsColor.cgColor)
        context.setLineWidth(icon.strokeWidth)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.strokePath()
    }
}
