import DrakkarCore
import Foundation
import Testing

struct WorkspaceConfigTests {
    @Test("All keys decode; unknown keys are ignored")
    func full() throws {
        let json = """
            {"setup": "composer install", "teardown": "sail down", "copy": [".env", "storage/*.key"], "ports": 3}
            """
        let config = try WorkspaceConfig.decode(Data(json.utf8))
        #expect(
            config
                == WorkspaceConfig(setup: "composer install", teardown: "sail down", copy: [".env", "storage/*.key"])
        )
    }

    @Test("A value of the wrong type counts as missing and keeps the others")
    func wrongTypes() throws {
        let config = try WorkspaceConfig.decode(Data(#"{"setup": ["a"], "teardown": "b", "copy": [1, 2]}"#.utf8))
        #expect(config == WorkspaceConfig(setup: nil, teardown: "b", copy: nil))
        #expect(try WorkspaceConfig.decode(Data("{}".utf8)) == WorkspaceConfig())
    }

    @Test("Data that is not a JSON object throws")
    func notAnObject() {
        #expect(throws: DecodingError.self) { try WorkspaceConfig.decode(Data("[1]".utf8)) }
        #expect(throws: (any Error).self) { try WorkspaceConfig.decode(Data("nope".utf8)) }
    }

    @Test(".worktreeinclude: comments and blanks dropped, patterns kept")
    func worktreeInclude() {
        let text = "# local files\r\n.env*\n\n  config/local.php  \n!.env.example\n#.secret\n"
        #expect(WorkspaceConfig.worktreeInclude(text) == [".env*", "config/local.php", "!.env.example"])
        #expect(WorkspaceConfig.worktreeInclude("").isEmpty)
    }

    @Test("A copy pattern naming .drakkar/ itself is recognised and left out; one inside it is not")
    func drakkarFolderPattern() {
        for pattern in [".drakkar", ".drakkar/", "/.drakkar", "/.drakkar/", " .drakkar/ "] {
            #expect(WorkspaceConfig.namesDrakkarFolder(pattern), "\(pattern)")
        }
        for pattern in [".drakkar/lib.sh", ".drakkar*", "x/.drakkar/", ".drakkar.kept/", "drakkar/"] {
            #expect(!WorkspaceConfig.namesDrakkarFolder(pattern), "\(pattern)")
        }
        #expect(WorkspaceConfig.withoutDrakkarFolder([".env*", ".drakkar/", "vendor/"]) == [".env*", "vendor/"])
    }

    @Test("Command hash is stable and changes with either command")
    func commandHash() {
        let hash = WorkspaceConfig.commandHash(setup: "make setup", teardown: "make down")
        #expect(hash.count == 16)
        #expect(hash == WorkspaceConfig.commandHash(setup: "make setup", teardown: "make down"))
        #expect(hash != WorkspaceConfig.commandHash(setup: "make setup", teardown: "make down -v"))
        #expect(hash != WorkspaceConfig.commandHash(setup: "make setupmake down", teardown: nil))
        #expect(
            WorkspaceConfig.commandHash(setup: "ab", teardown: "c")
                != WorkspaceConfig.commandHash(setup: "a", teardown: "bc")
        )
    }

    @Test("Commands compare and hash with their file fingerprints; old records decode without them")
    func commandsWithFiles() throws {
        let plain = WorkspaceCommands(setup: "sh .drakkar/s.sh", teardown: nil)
        let withFile = WorkspaceCommands(setup: "sh .drakkar/s.sh", teardown: nil, files: [".drakkar/s.sh": "aa"])
        #expect(plain != withFile)
        #expect(plain.hash != withFile.hash)
        let old = try JSONDecoder().decode(WorkspaceCommands.self, from: Data(#"{"setup": "x"}"#.utf8))
        #expect(old.files.isEmpty)
        let round = try JSONDecoder().decode(WorkspaceCommands.self, from: JSONEncoder().encode(withFile))
        #expect(round == withFile)
    }

    @Test("Changed files are listed against the last approval of the same commands")
    func changedFiles() {
        let approved = WorkspaceCommands(setup: "s", teardown: nil, files: ["a": "1", "b": "1", "gone": "1"])
        let current = WorkspaceCommands(setup: "s", teardown: nil, files: ["a": "1", "b": "2", "new": "1"])
        #expect(current.changedFiles(since: [approved]) == ["b", "gone", "new"])
        #expect(current.changedFiles(since: []).isEmpty)
        #expect(approved.changedFiles(since: [approved]).isEmpty)
    }
}
