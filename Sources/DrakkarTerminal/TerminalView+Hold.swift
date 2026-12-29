import AppKit
import GhosttyKit

struct TerminalHold {
    var grid: TerminalGridSize
    var layer: CALayer?
    var following: Task<Void, Never>?
}

extension TerminalView {
    private static let followInterval = Duration.milliseconds(250)
    private static let gridLimit = 1000

    package var heldGrid: TerminalGridSize? { elsewhere.hold?.grid }

    /// Keeps the terminal at `grid` whatever the size of the view, its font and its display, until `nil` gives the
    /// size back to the window.
    ///
    /// Before the terminal has started, it starts with that grid. The view shows a smaller grid in its top left
    /// corner and the bottom of a taller one, or the cursor when that is higher up.
    package func holdGrid(_ grid: TerminalGridSize?) {
        guard grid != heldGrid else { return }
        if let grid {
            if elsewhere.hold == nil { elsewhere.hold = TerminalHold(grid: grid) } else { elsewhere.hold?.grid = grid }
            updateSurfaceSize()
        } else {
            endHold()
        }
    }

    private func endHold() {
        elsewhere.hold?.following?.cancel()
        let heldSize = gridSize
        watchRedraw(afterNewSize: true)
        defer { if gridSize == heldSize { dropRedraw() } }
        let surfaceLayer = elsewhere.hold?.layer
        elsewhere.hold = nil
        if let surfaceLayer {
            surfaceLayer.removeFromSuperlayer()
            if let layer { surfaceLayer.frame = layer.frame }
            layer = surfaceLayer
        }
        if window != nil {
            updateSurfaceSize()
        } else if bounds.width > 0, bounds.height > 0 {
            // Out of its window, as a tab in the background may be, the view still has the size it had there.
            setSurfaceSize(NSSize(width: bounds.width * surfaceScale, height: bounds.height * surfaceScale))
        }
    }

    var surfaceLayer: CALayer? { elsewhere.hold?.layer ?? layer }

    var surfaceScale: CGFloat { window?.backingScaleFactor ?? surfaceLayer?.contentsScale ?? 1 }

    var surfaceFrame: NSRect { elsewhere.hold?.layer?.frame ?? bounds }

    func pixels(of grid: TerminalGridSize) -> NSSize {
        guard let surface else { return .zero }
        let cell = ghostty_surface_size(surface)
        // As libghostty rounds each side of the padding, `window-padding-x` and `-y` of the configuration.
        let padding = NSSize(
            width: (TerminalConfiguration.padding.width * surfaceScale).rounded(.down) * 2,
            height: (TerminalConfiguration.padding.height * surfaceScale).rounded(.down) * 2
        )
        let columns = min(max(grid.columns, 1), Self.gridLimit)
        let rows = min(max(grid.rows, 1), Self.gridLimit)
        return NSSize(
            width: CGFloat(columns) * CGFloat(cell.cell_width_px) + padding.width,
            height: CGFloat(rows) * CGFloat(cell.cell_height_px) + padding.height
        )
    }

    func placeHeldSurface() {
        guard let hold = elsewhere.hold, let surface else { return }
        if hold.layer == nil { wrapSurfaceLayer() }
        guard let surfaceLayer = elsewhere.hold?.layer else { return }
        let pixels = ghostty_surface_size(surface)
        let size = NSSize(
            width: CGFloat(pixels.width_px) / surfaceScale,
            height: CGFloat(pixels.height_px) / surfaceScale
        )
        let frame = NSRect(origin: NSPoint(x: 0, y: bounds.height - size.height + hiddenTop(of: size)), size: size)
        if surfaceLayer.frame != frame {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            surfaceLayer.frame = frame
            CATransaction.commit()
        }
        followCursor(size.height > bounds.height)
    }

    private func hiddenTop(of size: NSSize) -> CGFloat {
        guard let surface, size.height > bounds.height else { return 0 }
        var (x, bottom, width, height) = (0.0, 0.0, 0.0, 0.0)
        ghostty_surface_ime_point(surface, &x, &bottom, &width, &height)
        let aboveCursor = bottom - height - TerminalConfiguration.padding.height
        let hidden = min(size.height - bounds.height, max(aboveCursor, 0))
        return (hidden * surfaceScale).rounded() / surfaceScale
    }

    /// libghostty draws frames of the size of its layer and drops others, so a grid of another size than the view
    /// needs a layer of its own.
    private func wrapSurfaceLayer() {
        guard let surfaceLayer = layer else { return }
        let clip = CALayer()
        clip.masksToBounds = true
        clip.frame = surfaceLayer.frame
        layer = clip
        clip.addSublayer(surfaceLayer)
        elsewhere.hold?.layer = surfaceLayer
    }

    /// libghostty does not tell when the cursor moves.
    private func followCursor(_ follows: Bool) {
        guard follows else {
            elsewhere.hold?.following?.cancel()
            elsewhere.hold?.following = nil
            return
        }
        guard elsewhere.hold?.following == nil else { return }
        elsewhere.hold?.following = Task { [weak self] in
            while (try? await Task.sleep(for: Self.followInterval)) != nil {
                guard let self else { return }
                if window != nil { placeHeldSurface() }
            }
        }
    }
}
