import AppKit
import DrakkarCore
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Transcript search")
struct TranscriptSearchTests {
    private final class Recorder: TranscriptViewDelegate {
        /// Whether a search was under way each time the delegate heard of new lines.
        var searchingOnChange: [Bool] = []

        func transcriptView(_ view: TranscriptView, didChangeCurrentPrompt index: Int?) {}

        func transcriptViewDidChangeFolding(_ view: TranscriptView) {
            searchingOnChange.append(view.isSearching)
        }

        func transcriptViewDidUpdateMatches(_ view: TranscriptView) {}
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<500 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    @Test("A live update is searched again before the delegate hears of it, so the dropped matches do not count as none")
    func liveUpdateSearchesFirst() async {
        let view = TranscriptView()
        view.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        let recorder = Recorder()
        view.delegate = recorder
        var items: [TranscriptItem] = [.prompt(text: "first", date: nil), .answer(markdown: "a streamed word")]
        view.setItems(items)
        view.search("word")
        #expect(view.isSearching)
        #expect(await eventually { !view.isSearching })
        #expect(view.matchCount == 1)
        items[1] = .answer(markdown: "a streamed word and more")
        view.setItems(items)
        #expect(recorder.searchingOnChange.last == true)
        #expect(await eventually { !view.isSearching })
        #expect(view.matchCount == 1)
    }
}
