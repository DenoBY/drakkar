import DrakkarModel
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
        #expect(WorkspaceConfig.copyListPatterns(text) == [".env*", "config/local.php", "!.env.example"])
        #expect(WorkspaceConfig.copyListPatterns("").isEmpty)
    }

    @Test("A copy pattern naming .drakkar/workspace/ or the .drakkar/ holding it is left out; one inside them is not")
    func drakkarFolderPattern() {
        for pattern in [
            ".drakkar", ".drakkar/", "/.drakkar", "/.drakkar/", ".drakkar/workspace", ".drakkar/workspace/",
            "/.drakkar/workspace", "/.drakkar/workspace/", " .drakkar/workspace/ ",
        ] {
            #expect(WorkspaceConfig.namesDrakkarFolder(pattern), "\(pattern)")
        }
        for pattern in [
            ".drakkar/workspace/lib.sh", ".drakkar/automations/", ".drakkar*", "x/.drakkar/workspace/",
            ".drakkar.kept/",
            "drakkar/",
        ] {
            #expect(!WorkspaceConfig.namesDrakkarFolder(pattern), "\(pattern)")
        }
        #expect(
            WorkspaceConfig.withoutDrakkarFolder([".env*", ".drakkar/workspace/", "vendor/"]) == [".env*", "vendor/"]
        )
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
        let plain = WorkspaceCommands(setup: "sh .drakkar/workspace/s.sh", teardown: nil)
        let withFile = WorkspaceCommands(
            setup: "sh .drakkar/workspace/s.sh",
            teardown: nil,
            files: [".drakkar/workspace/s.sh": "aa"]
        )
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

    @Test("The full setup reads from its key leniently and is one of the commands the user approves")
    func fullSetupKey() throws {
        let config = try WorkspaceConfig.decode(Data(#"{"setup": "make up", "fullSetup": "make full"}"#.utf8))
        #expect(config.fullSetup == "make full")
        #expect(config.commands == WorkspaceCommands(setup: "make up", teardown: nil, fullSetup: "make full"))
        let wrongType = try WorkspaceConfig.decode(Data(#"{"setup": "make up", "fullSetup": 1}"#.utf8))
        #expect(wrongType == WorkspaceConfig(setup: "make up"))
    }

    @Test("An approval made before the full setup decodes without one and matches settings without one")
    func approvalBeforeFullSetup() throws {
        let old = #"{"setup": "make up", "teardown": "make down", "files": {".drakkar/workspace/up.sh": "aa"}}"#
        let decoded = try JSONDecoder().decode(WorkspaceCommands.self, from: Data(old.utf8))
        let current = WorkspaceCommands(
            setup: "make up",
            teardown: "make down",
            files: [".drakkar/workspace/up.sh": "aa"]
        )
        #expect(decoded.fullSetup == nil)
        #expect(decoded == current)
        #expect(decoded.hash == current.hash)
        #expect(decoded != WorkspaceCommands(setup: "make up", teardown: "make down", fullSetup: "make full"))
        let round = WorkspaceCommands(setup: "a", teardown: nil, fullSetup: "b", files: ["f": "1"])
        #expect(try JSONDecoder().decode(WorkspaceCommands.self, from: JSONEncoder().encode(round)) == round)
    }

    @Test("Without a full setup the hash is the pair's as before; a changed or moved full setup changes it")
    func fullSetupHash() {
        let files = [".drakkar/workspace/b.sh": "2", ".drakkar/workspace/a.sh": "1"]
        let plain = WorkspaceCommands(setup: "make up", teardown: "make down", files: files)
        let pairHash = WorkspaceConfig.commandHash(
            setup: "make up",
            teardown: "make down\u{0}.drakkar/workspace/a.sh=1\n.drakkar/workspace/b.sh=2"
        )
        #expect(plain.hash == pairHash)
        let full = WorkspaceCommands(setup: "make up", teardown: "make down", fullSetup: "make full", files: files)
        #expect(full.hash != plain.hash)
        let changed = WorkspaceCommands(
            setup: "make up",
            teardown: "make down",
            fullSetup: "make full -v",
            files: files
        )
        #expect(changed.hash != full.hash)
        let moved = WorkspaceCommands(setup: "make full", teardown: "make down", fullSetup: "make up", files: files)
        #expect(moved.hash != full.hash)
        let intoSetup = WorkspaceCommands(setup: "make full", teardown: nil)
        #expect(intoSetup.hash != WorkspaceCommands(setup: nil, teardown: nil, fullSetup: "make full").hash)
    }

    @Test("Changed files are listed against the last approval with the same full setup too")
    func changedFilesWithFullSetup() {
        let withFull = WorkspaceCommands(setup: "s", teardown: nil, fullSetup: "f", files: ["a": "1"])
        let withoutFull = WorkspaceCommands(setup: "s", teardown: nil, files: ["a": "2"])
        #expect(withFull.changedFiles(since: [withFull, withoutFull]).isEmpty)
        #expect(withoutFull.changedFiles(since: [withoutFull, withFull]).isEmpty)
    }

    @Test("A full setup waits for Allow on its own, keeps its author and survives a save and load")
    func pendingFullSetup() throws {
        let pending = PendingWorkspaceCommands.waiting(.fullSetup, as: "make full", by: .agent(.claude), besides: nil)
        #expect(pending.waiting == [.fullSetup])
        #expect(pending.fullSetup == "make full" && pending.setup == nil)
        #expect(pending.command(.fullSetup, else: "mine") == "make full")
        #expect(pending.command(.setup, else: "mine") == "mine")
        let decoded = try JSONDecoder().decode(PendingWorkspaceCommands.self, from: JSONEncoder().encode(pending))
        #expect(decoded == pending)

        let both = PendingWorkspaceCommands.waiting(.setup, as: "make up", by: .projectFile, besides: pending)
        #expect(both.authors == [.setup: .projectFile, .fullSetup: .agent(.claude)])
        #expect(both.fullSetup == "make full" && both.by == .agent(.claude))
        let left = try #require(both.without([.setup]))
        #expect(left == pending)
        #expect(left.without([.fullSetup]) == nil)
        #expect(PendingWorkspaceCommands.Command.fullSetup.pick(setup: 1, teardown: 2, fullSetup: 3) == 3)
    }

    @Test("A removal keeps the user's command running, shows none, and holds the text it was saved over")
    func pendingRemoval() throws {
        let pending = PendingWorkspaceCommands.waiting(
            .teardown,
            as: nil,
            removing: "make down\n",
            by: .agent(.claude),
            besides: nil
        )
        #expect(pending.removes(.teardown) && !pending.removes(.setup) && !pending.hasNewText)
        #expect(pending.command(.teardown, else: "make down") == nil)
        #expect(pending.running(.teardown, else: "make down") == "make down")
        #expect(pending.running(.setup, else: "make up") == "make up")
        #expect(pending.removedText(of: .teardown) == "make down")

        let mixed = PendingWorkspaceCommands.waiting(.setup, as: "make new", by: .agent(.claude), besides: pending)
        #expect(mixed.hasNewText && mixed.removes(.teardown))
        #expect(mixed.running(.setup, else: "make up") == "make new")
        #expect(mixed.removedText(of: .teardown) == "make down")
        #expect(mixed.without([.setup]) == pending)

        let typed = PendingWorkspaceCommands.waiting(.teardown, as: "make other", by: .agent(.claude), besides: pending)
        #expect(typed.removedText(of: .teardown) == nil)
    }

    @Test("A removal's text survives a save and load; a record written without it still reads")
    func pendingRemovalCoding() throws {
        let pending = PendingWorkspaceCommands.waiting(
            .fullSetup,
            as: nil,
            removing: "make full",
            by: .agent(.claude),
            besides: nil
        )
        let data = try JSONEncoder().encode(pending)
        #expect(String(bytes: data, encoding: .utf8)?.contains("removedTexts") == true)
        #expect(try JSONDecoder().decode(PendingWorkspaceCommands.self, from: data) == pending)

        let plain = PendingWorkspaceCommands.waiting(.setup, as: "make up", by: .projectFile, besides: nil)
        #expect(String(bytes: try JSONEncoder().encode(plain), encoding: .utf8)?.contains("removedTexts") == false)

        let old = #"{"by": {"projectFile": {}}, "waiting": ["setup", "teardown"], "setup": "make up"}"#
        let read = try JSONDecoder().decode(PendingWorkspaceCommands.self, from: Data(old.utf8))
        #expect(read.removes(.teardown) && read.removedText(of: .teardown) == nil)
        #expect(read.holdingRemovedTexts([.teardown: "make down"]).removedText(of: .teardown) == "make down")
    }
}
