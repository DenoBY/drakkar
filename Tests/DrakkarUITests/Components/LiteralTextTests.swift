import AppKit
import DrakkarTestSupport
import SwiftUI
import Testing

@testable import DrakkarUI

// Serialized: the windows of the tests share one field editor.
@MainActor
@Suite("A literal SwiftUI field takes the text as typed", .serialized, .hangGuard)
struct LiteralTextTests {
    private struct Fields: View {
        @State var host = ""
        @State var port = ""
        @State var note = ""

        var body: some View {
            VStack {
                TextField("", text: $host).literalText()
                TextField("", text: $port).literalText()
                TextField("", text: $note)
            }
            .frame(width: 300, height: 120)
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
                return found.count == 3 ? found.sorted { top($0) > top($1) } : nil
            }
        )
        let (host, note) = (shown[0], shown[2])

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

    @Test("Going between two literal fields either way keeps both literal, and the next plain field gets all back")
    func betweenLiteralFields() async throws {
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
                return found.count == 3 ? found.sorted { top($0) > top($1) } : nil
            }
        )
        func literal() -> Bool {
            (window.firstResponder as? NSTextView).map {
                $0.inlinePredictionType == .no && !$0.isAutomaticTextReplacementEnabled
            } ?? false
        }

        for order in [[shown[0], shown[1]], [shown[1], shown[0]]] {
            for field in order {
                window.makeFirstResponder(field)
                #expect(await eventually { literal() })
                await Bench.drain()
                #expect(literal())
            }
            window.makeFirstResponder(shown[2])
            #expect(await eventually { !literal() })
            let shared = try #require(window.firstResponder as? NSTextView)
            #expect(shared.isAutomaticTextReplacementEnabled)
        }
    }
}
