import AppKit
import DrakkarCore
import DrakkarState

final class TerminalCoverView: Surface {
    var onPress: (() -> Void)?
    private var message: EmptyStateView?
    private var word: String?

    init() {
        super.init(background: Theme.Color.surfaceTerminal)
        showsPointingHand = true
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ cover: TerminalCover?) {
        isHidden = cover == nil
        guard word != cover?.word else { return }
        word = cover?.word
        message?.removeFromSuperview()
        message = word.map {
            EmptyStateView(
                icon: .phone,
                title: "Controlled from \($0)",
                message: "Click or press any key to take it back."
            )
        }
        if let message { addSubview(message) }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        message?.frame = bounds
    }

    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

    override func mouseDown(with event: NSEvent) { onPress?() }
    override func rightMouseDown(with event: NSEvent) { onPress?() }
    override func otherMouseDown(with event: NSEvent) { onPress?() }
    override func scrollWheel(with event: NSEvent) {}
}
