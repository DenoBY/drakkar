#if DEBUG
import AppKit
import DrakkarUI
import Foundation

extension ConnectionsSettingsScenario {
    static let revealedValue = "new-secret-value"

    /// Change secret of a plain secret shows dots in its field; the eye at the field's right end shows the same value
    /// as plain text and hides it again, the keyboard staying in the field; the eye sits in the middle of the field's
    /// height and the text stops before it.
    static func revealSecret(_ s: ScenarioContext, settings: NSWindow) async throws {
        let label = "Value of DEPLOY_TOKEN"
        try await s.step("Click Change at Value") {
            try s.user.press(try s.ui.accessibleButton("Change", in: settings))
        } expect: {
            _ = try s.ui.requireDialog("Change secret", in: settings)
            _ = try field(label, s, in: settings)
        }
        try await s.step("Type a new value") {
            let box = try field(label, s, in: settings)
            try s.user.focus(box.field)
            s.user.type(revealedValue, in: settings)
        } expect: {
            try requireValue(revealedValue, shown: false, s, in: settings)
        }
        await s.shot("change-secret-hidden", of: settings)
        try await s.step("Click the eye") {
            try s.user.press(try eye(of: try field(label, s, in: settings), s))
        } expect: {
            try requireValue(revealedValue, shown: true, s, in: settings)
        }
        await s.shot("change-secret-shown", of: settings)
        try await s.step("Click the eye again") {
            try s.user.press(try eye(of: try field(label, s, in: settings), s))
        } expect: {
            try requireValue(revealedValue, shown: false, s, in: settings)
        }
        try await s.step("Click Cancel") {
            try s.user.press(try s.ui.button("Cancel", in: settings))
        } expect: {
            try s.check(s.ui.dialog("Change secret", in: settings) == nil, "the dialog closed", got: "still up")
        }
    }

    /// The eye at the right end of a secure field.
    private static func eye(of box: FieldBox, _ s: ScenarioContext) throws -> ChromeButton {
        try s.found(UIProbe.subtree(box).compactMap { $0 as? ChromeButton }.first, "the eye in the field")
    }

    /// The field of the dialog holds `value` with the keyboard, as plain text when `shown` and as dots otherwise; its
    /// eye names what a press does, sits in the middle of the field's height, and the text stops before it.
    private static func requireValue(
        _ value: String,
        shown: Bool,
        _ s: ScenarioContext,
        in window: NSWindow
    ) throws {
        let label = "Value of DEPLOY_TOKEN"
        let box = try field(label, s, in: window)
        let field = box.field
        try s.check(field.stringValue == value, "the field reading \(value)", got: field.stringValue)
        let isSecure = field.cell is NSSecureTextFieldCell
        try s.check(isSecure != shown, shown ? "plain text" : "dots", got: shown ? "dots" : "plain text")
        try s.check(box.isRevealed == shown, "revealed \(shown)", got: "\(box.isRevealed)")
        let editor = try s.found(field.currentEditor(), "the field's editor")
        let responder = window.firstResponder.map { "\($0)" } ?? "none"
        try s.check(window.firstResponder === editor, "the keyboard in the field", got: responder)
        try s.check(editor.string == value, "the editor reading \(value)", got: editor.string)
        try s.check(field.delegate != nil, "the field's delegate kept", got: "none")
        if shown, let text = editor as? NSTextView {
            let guesses = text.isAutomaticTextCompletionEnabled || text.inlinePredictionType != .no
            try s.check(!guesses, "the shown value taken as typed, no completion", got: "completion on")
        }
        let kept = field.accessibilityLabel() ?? "none"
        try s.check(kept == label, "the field's label kept", got: kept)
        let eye = try eye(of: box, s)
        let name = shown ? "Hide value" : "Show value"
        let read = eye.accessibilityLabel() ?? "none"
        try s.check(read == name, "the eye reading \(name)", got: read)
        try s.check(abs(eye.frame.midY - box.bounds.midY) <= 0.5, "the eye in the middle", got: "\(eye.frame)")
        try s.check(field.frame.maxX < eye.frame.minX, "the text before the eye", got: "\(field.frame) \(eye.frame)")
        try s.check(eye.frame.maxX < box.bounds.maxX, "the eye inside the field", got: "\(eye.frame)")
    }
}
#endif
