import AppKit
import GhosttyKit

/// An NSView hosting one libghostty surface: a live terminal.
package final class TerminalView: NSView {
    private var surface: ghostty_surface_t?
    private let workingDirectory: String?

    /// Creates a terminal that starts the login shell in `workingDirectory`.
    package init(workingDirectory: URL?) {
        self.workingDirectory = workingDirectory?.path
        super.init(frame: .zero)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    isolated deinit {
        if let surface { ghostty_surface_free(surface) }
    }

    override package var acceptsFirstResponder: Bool { true }

    override package func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateSurfaceSize()
    }

    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateSurfaceSize()
    }

    override package func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        guard let surface, let window else { return }
        let scale = window.backingScaleFactor
        ghostty_surface_set_content_scale(surface, scale, scale)
        updateSurfaceSize()
    }

    override package func becomeFirstResponder() -> Bool {
        if let surface { ghostty_surface_set_focus(surface, true) }
        return true
    }

    override package func resignFirstResponder() -> Bool {
        if let surface { ghostty_surface_set_focus(surface, false) }
        return true
    }

    override package func keyDown(with event: NSEvent) {
        interpretKeyEvents([event])
    }

    override package func insertText(_ insertString: Any) {
        let text = (insertString as? NSAttributedString)?.string ?? (insertString as? String) ?? ""
        send(text)
    }

    override package func doCommand(by selector: Selector) {
        switch selector {
        case #selector(insertNewline(_:)): send("\r")
        case #selector(deleteBackward(_:)): send("\u{7f}")
        case #selector(insertTab(_:)): send("\t")
        case #selector(cancelOperation(_:)): send("\u{1b}")
        default: break
        }
    }

    private func send(_ text: String) {
        guard let surface else { return }
        let length = text.utf8.count
        text.withCString { ghostty_surface_text(surface, $0, UInt(length)) }
    }

    /// Creates the surface on the first non-zero size: a zero-sized surface renders blank.
    private func updateSurfaceSize() {
        guard let window, bounds.width > 0, bounds.height > 0 else { return }
        if surface == nil { createSurface(scale: window.backingScaleFactor) }
        guard let surface else { return }
        let pixels = convertToBacking(bounds.size)
        ghostty_surface_set_size(surface, UInt32(pixels.width), UInt32(pixels.height))
    }

    private func createSurface(scale: Double) {
        guard let app = TerminalApp.shared else { return }
        var config = ghostty_surface_config_new()
        config.platform_tag = GHOSTTY_PLATFORM_MACOS
        config.platform.macos.nsview = Unmanaged.passUnretained(self).toOpaque()
        config.userdata = Unmanaged.passUnretained(self).toOpaque()
        config.scale_factor = scale
        // libghostty copies the config strings during ghostty_surface_new.
        surface = workingDirectory.withOptionalCString { cwd in
            config.working_directory = cwd
            return ghostty_surface_new(app.handle, &config)
        }
    }
}

extension Optional where Wrapped == String {
    fileprivate func withOptionalCString<Result>(_ body: (UnsafePointer<CChar>?) -> Result) -> Result {
        switch self {
        case .some(let string): string.withCString(body)
        case .none: body(nil)
        }
    }
}
