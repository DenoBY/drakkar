import DrakkarCore
import Testing

struct ServerNameTests {
    @Test func aDerivedNameAndNamesOfLettersDigitsSpacesAndMarksPass() {
        for name in ["203.0.113.148", "hetzner", "dev-1", "build_box 2", "сервер", "  hetzner  "] {
            #expect(ServerName.problem(name, others: ["This Mac"]) == nil, "\(name)")
        }
    }

    @Test func eachProblemHasItsSentence() {
        #expect(ServerName.problem("   ", others: []) == "The name can't be empty.")
        #expect(
            ServerName.problem(String(repeating: "a", count: 41), others: [])
                == "The name is longer than 40 characters."
        )
        #expect(ServerName.problem(String(repeating: "a", count: 40), others: []) == nil)
        #expect(ServerName.problem("-box", others: []) == "Start the name with a letter or a digit.")
        #expect(ServerName.problem("box/1", others: []) == "Use letters, digits, spaces, . - and _ in the name.")
        #expect(ServerName.problem("box:1", others: []) == "Use letters, digits, spaces, . - and _ in the name.")
    }

    @Test func anotherMachinesNameIsTakenWhateverItsCase() {
        #expect(ServerName.problem("HETZNER", others: ["hetzner"]) == "Another machine is named hetzner.")
        #expect(ServerName.problem("this mac", others: ["This Mac"]) == "Another machine is named This Mac.")
    }
}
