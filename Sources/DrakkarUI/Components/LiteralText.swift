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
    private var literal: LiteralEdit?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        focusObservation = nil
        restore()
        guard let window else { return }
        focusObservation = window.observe(\.firstResponder, options: [.initial]) { [weak self] _, _ in
            MainActor.assumeIsolated {
                // The field editor becomes first responder before the field makes itself its delegate, so the probes
                // look a hop later: in one hop every probe gives its settings back, in the next one takes them, and
                // never takes another probe's literal ones for the editor's own. The main actor keeps that order.
                self?.restoreUnlessEditing()
                Task { @MainActor in
                    self?.restoreUnlessEditing()
                    Task { @MainActor in self?.firstResponderChanged() }
                }
            }
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func isAccessibilityElement() -> Bool { false }

    private func firstResponderChanged() {
        guard let editor = window?.firstResponder as? NSTextView, editor.isFieldEditor,
            let field = editor.delegate as? NSTextField, covers(field)
        else {
            restore()
            return
        }
        guard literal?.editor !== editor || literal?.field !== field else { return }
        restore()
        literal = LiteralEdit(editor: editor, field: field, shared: SharedEditorSettings(of: editor, field: field))
        SharedEditorSettings.literal.apply(to: editor, field: field)
    }

    private func restoreUnlessEditing() {
        guard let literal else { return }
        let stillEditing = window?.firstResponder === literal.editor && literal.editor.delegate === literal.field
        if !stillEditing { restore() }
    }

    /// True when `field` lies over this view: SwiftUI puts the field and its background side by side.
    private func covers(_ field: NSTextField) -> Bool {
        guard field.window === window else { return false }
        let fieldFrame = field.convert(field.bounds, to: nil)
        let ownFrame = convert(bounds, to: nil)
        return ownFrame.contains(NSPoint(x: fieldFrame.midX, y: fieldFrame.midY))
    }

    private func restore() {
        guard let literal else { return }
        self.literal = nil
        literal.shared.apply(to: literal.editor, field: literal.field)
    }
}

/// The field a ``LiteralTextProbeView`` turned literal, with the shared editor's settings to give back.
private struct LiteralEdit {
    let editor: NSTextView
    let field: NSTextField
    let shared: SharedEditorSettings
}

/// What ``LiteralTextProbeView`` changes of the shared field editor and its field.
private struct SharedEditorSettings {
    var prediction: NSTextInputTraitType
    var spellingCorrection: Bool
    var replacement: Bool
    var quotes: Bool
    var dashes: Bool
    var completion: Bool

    static let literal = SharedEditorSettings(
        prediction: .no,
        spellingCorrection: false,
        replacement: false,
        quotes: false,
        dashes: false,
        completion: false
    )

    init(
        prediction: NSTextInputTraitType,
        spellingCorrection: Bool,
        replacement: Bool,
        quotes: Bool,
        dashes: Bool,
        completion: Bool
    ) {
        self.prediction = prediction
        self.spellingCorrection = spellingCorrection
        self.replacement = replacement
        self.quotes = quotes
        self.dashes = dashes
        self.completion = completion
    }

    init(of editor: NSTextView, field: NSTextField) {
        prediction = editor.inlinePredictionType
        spellingCorrection = editor.isAutomaticSpellingCorrectionEnabled
        replacement = editor.isAutomaticTextReplacementEnabled
        quotes = editor.isAutomaticQuoteSubstitutionEnabled
        dashes = editor.isAutomaticDashSubstitutionEnabled
        completion = field.isAutomaticTextCompletionEnabled
    }

    func apply(to editor: NSTextView, field: NSTextField) {
        editor.inlinePredictionType = prediction
        editor.isAutomaticSpellingCorrectionEnabled = spellingCorrection
        editor.isAutomaticTextReplacementEnabled = replacement
        editor.isAutomaticQuoteSubstitutionEnabled = quotes
        editor.isAutomaticDashSubstitutionEnabled = dashes
        field.isAutomaticTextCompletionEnabled = completion
    }
}
