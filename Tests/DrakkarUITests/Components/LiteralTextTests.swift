import AppKit
import DrakkarTestSupport
import SwiftUI
import Testing

@testable import DrakkarUI

@MainActor
@Suite("A literal SwiftUI field takes the text as typed")
struct LiteralTextTests {
    private struct Fields: View {
        @State var host = ""
        @State var note = ""

        var body: some View {
            VStack {
                TextField("", text: $host).literalText()
                TextField("", text: $note)
            }
            .frame(width: 300, height: 80)
        }
    }

    @Test("Its field editor predicts, completes, corrects and replaces nothing; the next field gets them back")
    func editorTurnsLiteralWhileEditing() async throws {
        let window = OffscreenWindow(size: NSSize(width: 400, height: 200))
        let hosting = NSHostingView(rootView: Fields())
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        func fields(in view: NSView) -> [NSTextField] {
            ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap { fields(in: $0) }
        }
        func top(_ field: NSTextField) -> CGFloat { field.convert(field.bounds, to: nil).maxY }
        let shown = try #require(
            await eventuallyRead { () -> [NSTextField]? in
                let found = fields(in: hosting).filter(\.isEditable)
                return found.count == 2 ? found.sorted { top($0) > top($1) } : nil
            }
        )
        let (host, note) = (shown[0], shown[1])

        window.makeFirstResponder(host)
        let editor = try #require(window.firstResponder as? NSTextView)
        #expect(await eventually { editor.inlinePredictionType == .no })
        #expect(!editor.isAutomaticTextReplacementEnabled)
        #expect(!editor.isAutomaticSpellingCorrectionEnabled)
        #expect(!host.isAutomaticTextCompletionEnabled)

        window.makeFirstResponder(note)
        let shared = try #require(window.firstResponder as? NSTextView)
        #expect(await eventually { shared.inlinePredictionType != .no })
        #expect(shared.isAutomaticTextReplacementEnabled)
        #expect(host.isAutomaticTextCompletionEnabled)
    }
}
