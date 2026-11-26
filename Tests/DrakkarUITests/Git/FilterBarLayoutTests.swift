import AppKit
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Git log filter bar layout")
struct FilterBarLayoutTests {
    /// Branch, User, Date and Paths with no filter set.
    private let chips: [CGFloat] = [72, 58, 58, 64]

    @Test("A wide log keeps one 34-point line: the search at its widest, the count flush right")
    func wide() {
        let frames = GitLogPanel.filterBar(width: 900, chips: chips, count: 120)
        #expect(frames.height == 34)
        #expect(frames.search == NSRect(x: 8, y: 4, width: 220, height: 26))
        #expect(frames.chips.map(\.minX) == [232, 308, 370, 432])
        #expect(frames.chips.allSatisfy { $0.minY == 4 })
        #expect(frames.count == NSRect(x: 772, y: 4, width: 120, height: 26))
    }

    @Test("The search gives up room down to 110 before any chip moves to a line below")
    func searchShrinksFirst() {
        let frames = GitLogPanel.filterBar(width: 420, chips: chips, count: nil)
        #expect(frames.height == 34)
        // 404 inside the padding, less the four chips and their gaps.
        #expect(frames.search.width == 136)
        #expect(frames.chips.last?.maxX == 412)
    }

    @Test("Chips that do not fit wrap to lines below, 30 apart, from the bar's padding; the search fills its line")
    func wraps() {
        let frames = GitLogPanel.filterBar(width: 260, chips: chips, count: nil)
        #expect(frames.search == NSRect(x: 8, y: 4, width: 168, height: 26))
        #expect(frames.chips[0] == NSRect(x: 180, y: 4, width: 72, height: 26))
        #expect(frames.chips[1] == NSRect(x: 8, y: 34, width: 58, height: 26))
        #expect(frames.chips[2] == NSRect(x: 70, y: 34, width: 58, height: 26))
        #expect(frames.chips[3] == NSRect(x: 132, y: 34, width: 64, height: 26))
        #expect(frames.height == 64)
    }

    @Test("A count that does not fit takes a line of its own, flush right")
    func countWraps() {
        let frames = GitLogPanel.filterBar(width: 520, chips: chips, count: 120)
        #expect(frames.height == 64)
        #expect(frames.search.width == 220)
        #expect(frames.chips.allSatisfy { $0.minY == 4 })
        #expect(frames.count == NSRect(x: 392, y: 34, width: 120, height: 26))
    }

    @Test("At any log width, nothing leaves the bar's padding or overlaps, even a chip wider than the log")
    func staysInside() {
        for width in stride(from: CGFloat(120), through: 1200, by: 10) {
            let frames = GitLogPanel.filterBar(width: width, chips: chips + [230], count: 130)
            let all = [frames.search] + frames.chips + [frames.count].compactMap { $0 }
            for (index, frame) in all.enumerated() {
                #expect(frame.minX >= 8 && frame.maxX <= width - 8, "width \(width), part \(index): \(frame)")
                #expect(frame.maxY <= frames.height - 4, "width \(width), part \(index): \(frame)")
                for other in all[(index + 1)...] {
                    #expect(!frame.intersects(other), "width \(width): \(frame) and \(other)")
                }
            }
        }
    }

    @Test("Fetch and refresh keeps the right end of the first line; the count stands 8 before it, or wraps flush right")
    func fetchButton() {
        let wide = GitLogPanel.filterBar(width: 900, chips: chips, count: 120, button: 24)
        #expect(wide.height == 34)
        #expect(wide.button == NSRect(x: 868, y: 5, width: 24, height: 24))
        #expect(wide.count == NSRect(x: 740, y: 4, width: 120, height: 26))

        let narrow = GitLogPanel.filterBar(width: 520, chips: chips, count: 120, button: 24)
        #expect(narrow.button == NSRect(x: 488, y: 5, width: 24, height: 24))
        #expect(narrow.count == NSRect(x: 392, y: 34, width: 120, height: 26))
        #expect(narrow.chips.allSatisfy { $0.maxX <= 480 })

        for width in stride(from: CGFloat(120), through: 1200, by: 10) {
            let frames = GitLogPanel.filterBar(width: width, chips: chips + [230], count: 130, button: 24)
            let all = [frames.search] + frames.chips + [frames.count, frames.button].compactMap { $0 }
            for (index, frame) in all.enumerated() {
                #expect(frame.minX >= 8 && frame.maxX <= width - 8, "width \(width), part \(index): \(frame)")
                for other in all[(index + 1)...] {
                    #expect(!frame.intersects(other), "width \(width): \(frame) and \(other)")
                }
            }
        }
    }

    @Test("Hide branches starts the first line, 4 before the search, the rest after it as before")
    func treeToggle() {
        let plain = GitLogPanel.filterBar(width: 900, chips: chips, count: 120, button: 24)
        let frames = GitLogPanel.filterBar(width: 900, chips: chips, count: 120, toggle: 24, button: 24)
        #expect(plain.toggle == nil)
        #expect(frames.toggle == NSRect(x: 8, y: 5, width: 24, height: 24))
        #expect(frames.search.minX == 36)
        #expect(frames.height == 34)
        #expect(frames.button == plain.button && frames.count == plain.count)

        for width in stride(from: CGFloat(120), through: 1200, by: 10) {
            let frames = GitLogPanel.filterBar(width: width, chips: chips + [230], count: 130, toggle: 24, button: 24)
            let all =
                [frames.toggle, frames.search].compactMap { $0 } + frames.chips
                + [frames.count, frames.button].compactMap { $0 }
            for (index, frame) in all.enumerated() {
                #expect(frame.minX >= 8 && frame.maxX <= width - 8, "width \(width), part \(index): \(frame)")
                for other in all[(index + 1)...] {
                    #expect(!frame.intersects(other), "width \(width): \(frame) and \(other)")
                }
            }
        }
    }
}
