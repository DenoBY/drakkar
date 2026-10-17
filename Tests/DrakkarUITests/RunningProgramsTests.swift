import DrakkarState
import Foundation
import Testing

@testable import DrakkarUI

@Suite("How the close questions name running programs")
struct RunningProgramsTests {
    private func phrase(_ names: [String], unnamed: Int = 0) -> String {
        RunningPrograms.parts(names: names, unnamed: unnamed).map(\.text).joined()
    }

    @Test("One, two and three programs, as on the board")
    func counts() {
        #expect(phrase(["npm run dev"]) == "npm run dev")
        #expect(phrase(["npm run dev", "vim notes.md"]) == "npm run dev and vim notes.md")
        #expect(phrase(["npm run dev", "vim notes.md", "top"]) == "npm run dev, vim notes.md and 1 more")
    }

    @Test("Unreadable command lines are counted, never named")
    func unnamed() {
        #expect(phrase([], unnamed: 1) == "a program")
        #expect(phrase([], unnamed: 3) == "3 programs")
        #expect(phrase(["npm run dev"], unnamed: 1) == "npm run dev and 1 more")
    }

    @Test("Command lines are the mono parts")
    func commandParts() {
        let parts = RunningPrograms.parts(names: ["npm run dev", "vim notes.md"], unnamed: 0)
        #expect(parts.filter(\.isCommand).map(\.text) == ["npm run dev", "vim notes.md"])
    }

    @Test("The sentence's end follows the count")
    func consequence() {
        #expect(RunningPrograms.consequence(count: 1) == " is running in it; closing stops it.")
        #expect(RunningPrograms.consequence(count: 2) == " are running in it; closing stops both.")
        #expect(RunningPrograms.consequence(count: 3) == " are running in it; closing stops them.")
    }
}
