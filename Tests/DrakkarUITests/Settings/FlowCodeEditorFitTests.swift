import AppKit
import DrakkarCore
import DrakkarTestSupport
import SwiftUI
import Testing

@testable import DrakkarUI

@MainActor
@Suite("A Settings editor that grows with its text shows every wrapped row", .hangGuard)
struct FlowCodeEditorFitTests {
    private static let config = """
        {
          "mcpServers": {
            "github": {
              "url": "https://api.githubcopilot.com/mcp/",
              "headers": { "Authorization": "Bearer ${GITHUB_TOKEN}", "X-Client": "drakkar" }
            }
          }
        }
        """

    @Test("The editor is as tall as its rows, wrapped ones too, and follows a change of width")
    func growsWithWrappedRows() async throws {
        let fit = FlowCodeFit(minLines: 3, maxHeight: 1000)
        let host = NSHostingView(
            rootView: VStack(spacing: 0) {
                FlowCodeEditor(
                    text: Self.config,
                    language: SyntaxLanguage.forPath("config.json"),
                    isEditable: true,
                    placeholder: "",
                    fit: fit
                )
                Spacer(minLength: 0)
            }
        )
        let window = Bench.window(with: host, size: NSSize(width: 900, height: 600))
        Bench.settle(window)
        let scroll = try #require(Self.scrollView(in: host))
        let text = try #require(scroll.documentView as? CodeTextView)
        let lines = CGFloat(Self.config.count { $0 == "\n" } + 1)

        func showsEveryRow() -> Bool {
            Bench.settle(window)
            return text.frame.height <= scroll.contentView.bounds.height && scroll.contentView.bounds.minY == 0
        }

        #expect(await eventually { showsEveryRow() })
        let wide = scroll.frame.height
        #expect(wide >= lines * FilesMetrics.codeLineHeight)

        host.setFrameSize(NSSize(width: 360, height: 600))
        #expect(await eventually { showsEveryRow() && scroll.frame.height > wide })
    }

    @Test("Before its first layout it is a row per line, at least the fewest rows and at most the cap")
    func estimate() {
        let fit = FlowCodeFit(minLines: 3, maxHeight: 5 * FilesMetrics.codeLineHeight)
        #expect(fit.height(ofText: "{}", laidOut: nil) == 3 * FilesMetrics.codeLineHeight)
        #expect(fit.height(ofText: "{\n}\n{\n}", laidOut: nil) == 4 * FilesMetrics.codeLineHeight)
        #expect(fit.height(ofText: "{}", laidOut: 10 * FilesMetrics.codeLineHeight) == 5 * FilesMetrics.codeLineHeight)
    }

    private static func scrollView(in view: NSView) -> ChromeScrollView? {
        for child in view.subviews {
            if let scroll = (child as? ChromeScrollView) ?? scrollView(in: child) { return scroll }
        }
        return nil
    }
}
