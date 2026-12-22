import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Add connection's form")
struct ConnectionAddFormTests {
    /// The SSH form in a window, the key chosen from the menu.
    private func sshForm() throws -> (ConnectionAddBody, NSWindow) {
        let body = ConnectionAddBody(
            form: ConnectionAddForm(
                draft: ConnectionAddDraft(mode: .ssh, key: .file("~/.ssh/id_rsa")),
                changesKeyOf: nil,
                naming: { ConnectionNaming() },
                test: { _ in ConnectionsStore.DraftResult(state: .running) },
                trust: { _, _ in nil }
            )
        )
        let window = Bench.window(with: body, size: NSSize(width: 560, height: 360))
        Bench.settle(window)
        return (body, window)
    }

    private func field(_ label: String, in body: NSView) throws -> NSTextField {
        try #require(
            Self.views(in: body).compactMap { $0 as? NSTextField }.first { $0.accessibilityLabel() == label }
        )
    }

    private static func views(in view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(views)
    }

    /// Types `text` in `field` key by key, as a person does.
    private func type(_ text: String, in field: NSTextField, window: NSWindow) throws {
        window.makeFirstResponder(field)
        for character in text {
            let event = try #require(
                NSEvent.keyEvent(
                    with: .keyDown,
                    location: .zero,
                    modifierFlags: [],
                    timestamp: 0,
                    windowNumber: window.windowNumber,
                    context: nil,
                    characters: String(character),
                    charactersIgnoringModifiers: String(character),
                    isARepeat: false,
                    keyCode: 0
                )
            )
            window.sendEvent(event)
        }
    }

    @Test("A user typed while macOS shows its guess of the next word goes in as typed, and the form adds it")
    func predictionStaysOut() throws {
        let (body, window) = try sshForm()
        defer { window.close() }
        try type("192.0.2.10", in: try field("Name", in: body), window: window)
        try type("192.0.2.10", in: try field("Host", in: body), window: window)
        let port = try field("Port", in: body)
        port.stringValue = ""
        try type("2222", in: port, window: window)
        let user = try field("User", in: body)
        try type("j.novak", in: user, window: window)
        // An inline prediction stands in the field editor as marked text until it is taken.
        let editor = try #require(user.currentEditor() as? NSTextView)
        editor.setMarkedText(" is", selectedRange: NSRange(location: 0, length: 0), replacementRange: NSRange())
        #expect(editor.hasMarkedText())

        #expect(body.form.canConfirm)
        let input = body.form.input
        #expect(input.user == "j.novak")
        #expect(input.port == 2222)
        let connection = try Connection.ssh(
            name: input.name,
            host: input.host,
            port: input.port,
            user: input.user,
            key: .file("~/.ssh/id_rsa")
        )
        #expect(connection.name == "192-0-2-10")
    }

    @Test("The form's fields guess, complete, correct and replace nothing")
    func fieldsTakeTextAsTyped() throws {
        let (body, window) = try sshForm()
        defer { window.close() }
        for label in ["Name", "Host", "Port", "User"] {
            let field = try field(label, in: body)
            window.makeFirstResponder(field)
            let editor = try #require(field.currentEditor() as? NSTextView)
            #expect(editor.inlinePredictionType == .no, "\(label)")
            #expect(!editor.isAutomaticTextCompletionEnabled, "\(label)")
            #expect(!editor.isAutomaticSpellingCorrectionEnabled, "\(label)")
            #expect(!editor.isAutomaticTextReplacementEnabled, "\(label)")
            // The window's shared editor keeps its settings for the other fields.
            #expect(editor !== window.fieldEditor(false, for: nil))
        }
    }

    @Test("The reason of a failed save goes as the user edits any field")
    func saveProblemClears() throws {
        let (body, window) = try sshForm()
        defer { window.close() }
        let box = try #require(Self.views(in: body).compactMap { $0 as? ConnectionProblemBox }.first)
        for label in ["Name", "Host", "Port", "User"] {
            body.show(saveProblem: "This user can't be used. Write the user's login name.")
            #expect(!box.isHidden)
            try type("x", in: try field(label, in: body), window: window)
            #expect(box.isHidden, "\(label)")
        }
    }
}
