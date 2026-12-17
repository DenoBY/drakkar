import AppKit
import SwiftUI

extension View {
    /// Takes the text of the `TextField` this modifies exactly as typed, for a name, host, user or path: no
    /// predictions, completions, corrections or replacements, as ``FieldBox`` with `isLiteral` does in AppKit.
    func literalText() -> some View {
        autocorrectionDisabled().background(LiteralTextProbe())
    }
}

/// Turns the window's shared field editor literal while it edits the field under it, and back when it leaves.
///
/// SwiftUI has no modifier for macOS text replacements and inline predictions, and owns the field's cell, so the
/// field editor cannot be one of its own as in ``FieldBox``.
private struct LiteralTextProbe: NSViewRepresentable {
    func makeNSView(context: Context) -> LiteralTextProbeView { LiteralTextProbeView() }

    func updateNSView(_ view: LiteralTextProbeView, context: Context) {}
}

final class LiteralTextProbeView: NSView {
    private var focusObservation: NSKeyValueObservation?
    /// The field this probe turned literal, with its own completion to give back.
    private var edited: (field: NSTextField, completion: Bool)?
    /// The shared field editor this probe turned literal, or took on from another literal field.
    private weak var editor: NSTextView?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        focusObservation = nil
        release()
        guard let window else { return }
        focusObservation = window.observe(\.firstResponder, options: [.initial]) { [weak self] _, _ in
            MainActor.assumeIsolated {
                self?.look()
                // The field editor becomes first responder before the field makes itself its delegate.
                Task { @MainActor in self?.look() }
            }
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func isAccessibilityElement() -> Bool { false }

    /// Turns the field editor literal while it edits the field under this view, and gives it back otherwise; it looks
    /// only at what is now, so the probes of a window may look in any order.
    private func look() {
        let editor = (window?.firstResponder as? NSTextView).flatMap { $0.isFieldEditor ? $0 : nil }
        if let editor, let field = editor.delegate as? NSTextField, covers(field) {
            take(editor, editing: field)
        } else {
            release()
            if let editor { LiteralEditing.restoreIfLeft(editor) }
        }
    }

    private func take(_ editor: NSTextView, editing field: NSTextField) {
        if edited?.field !== field {
            release()
            edited = (field, field.isAutomaticTextCompletionEnabled)
            field.isAutomaticTextCompletionEnabled = false
        }
        self.editor = editor
        LiteralEditing.take(editor, for: self)
    }

    private func release() {
        if let edited { edited.field.isAutomaticTextCompletionEnabled = edited.completion }
        edited = nil
        guard let editor else { return }
        self.editor = nil
        LiteralEditing.give(editor, from: self)
    }

    /// True when `field` lies over this view: SwiftUI puts the field and its background side by side.
    private func covers(_ field: NSTextField) -> Bool {
        guard field.window === window else { return false }
        let fieldFrame = field.convert(field.bounds, to: nil)
        let ownFrame = convert(bounds, to: nil)
        return ownFrame.contains(NSPoint(x: fieldFrame.midX, y: fieldFrame.midY))
    }
}

/// A shared field editor turned literal: its own settings to give back, and the probe whose field it edits now, which
/// a probe whose field it edited before passes it on to without giving the settings back.
private final class LiteralEditing {
    weak var owner: LiteralTextProbeView?
    let shared: SharedEditorSettings

    // Safe: only its address is used, as an associated object's key; its value is never read or written.
    nonisolated(unsafe) private static var key: UInt8 = 0

    private init(owner: LiteralTextProbeView, shared: SharedEditorSettings) {
        self.owner = owner
        self.shared = shared
    }

    private static func of(_ editor: NSTextView) -> LiteralEditing? {
        objc_getAssociatedObject(editor, &key) as? LiteralEditing
    }

    /// Turns `editor` literal for `probe`, keeping its own settings once: an editor literal already stays so.
    static func take(_ editor: NSTextView, for probe: LiteralTextProbeView) {
        if let literal = of(editor) {
            literal.owner = probe
            return
        }
        let literal = LiteralEditing(owner: probe, shared: SharedEditorSettings(of: editor))
        objc_setAssociatedObject(editor, &key, literal, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        SharedEditorSettings.literal.apply(to: editor)
    }

    /// Gives `editor` its settings back, unless another probe's field took it on.
    static func give(_ editor: NSTextView, from probe: LiteralTextProbeView) {
        guard let literal = of(editor), literal.owner === probe || literal.owner == nil else { return }
        restore(editor, literal)
    }

    /// Gives `editor` its settings back when the probe that kept it literal is gone.
    static func restoreIfLeft(_ editor: NSTextView) {
        guard let literal = of(editor), literal.owner == nil else { return }
        restore(editor, literal)
    }

    private static func restore(_ editor: NSTextView, _ literal: LiteralEditing) {
        objc_setAssociatedObject(editor, &key, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        literal.shared.apply(to: editor)
    }
}

/// What ``LiteralTextProbeView`` changes of the shared field editor.
private struct SharedEditorSettings {
    var prediction: NSTextInputTraitType
    var spellingCorrection: Bool
    var replacement: Bool
    var quotes: Bool
    var dashes: Bool

    static let literal = SharedEditorSettings(
        prediction: .no,
        spellingCorrection: false,
        replacement: false,
        quotes: false,
        dashes: false
    )

    init(prediction: NSTextInputTraitType, spellingCorrection: Bool, replacement: Bool, quotes: Bool, dashes: Bool) {
        self.prediction = prediction
        self.spellingCorrection = spellingCorrection
        self.replacement = replacement
        self.quotes = quotes
        self.dashes = dashes
    }

    init(of editor: NSTextView) {
        prediction = editor.inlinePredictionType
        spellingCorrection = editor.isAutomaticSpellingCorrectionEnabled
        replacement = editor.isAutomaticTextReplacementEnabled
        quotes = editor.isAutomaticQuoteSubstitutionEnabled
        dashes = editor.isAutomaticDashSubstitutionEnabled
    }

    func apply(to editor: NSTextView) {
        editor.inlinePredictionType = prediction
        editor.isAutomaticSpellingCorrectionEnabled = spellingCorrection
        editor.isAutomaticTextReplacementEnabled = replacement
        editor.isAutomaticQuoteSubstitutionEnabled = quotes
        editor.isAutomaticDashSubstitutionEnabled = dashes
    }
}
