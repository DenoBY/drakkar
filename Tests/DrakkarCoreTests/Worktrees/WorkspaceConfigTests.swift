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
}
