import DrakkarModel
import Foundation
import Testing

/// What git prints about a project's place, read from its own output.
struct PlaceGitOutputTests {
    @Test
    func worktreesAreCountedByTheirEntries() {
        let list = """
            worktree /home/dev/projects/sundial
            HEAD 0a1b2c3d4e5f60718293a4b5c6d7e8f901234567
            branch refs/heads/main

            worktree /home/dev/.drakkar/worktrees/sundial-1a2b/ws-1
            HEAD 0a1b2c3d4e5f60718293a4b5c6d7e8f901234567
            branch refs/heads/ws-1
            locked

            """
        #expect(PlaceGitOutput.worktreeCount(ofPorcelain: list) == 2)
        #expect(PlaceGitOutput.worktreeCount(ofPorcelain: "") == 0)
    }

    @Test
    func objectsCountLooseAndPackedKiB() {
        let counts = """
            count: 12
            size: 48
            in-pack: 10850
            packs: 1
            size-pack: 2400
            prune-packable: 0
            garbage: 0
            size-garbage: 0

            """
        #expect(PlaceGitOutput.objectBytes(ofCounts: counts) == (48 + 2400) * 1024)
        #expect(PlaceGitOutput.objectBytes(ofCounts: "size: many\nnoise") == 0)
    }

    @Test(arguments: [
        ("Receiving objects:  48% (5210/10850), 12.40 MiB | 3.10 MiB/s", 0.336),
        ("Receiving objects: 100% (10850/10850), 25.80 MiB | 3.20 MiB/s, done.", 0.7),
        ("Resolving deltas:  50% (100/200)", 0.775),
        ("Updating files: 100% (512/512), done.", 1.0),
    ])
    func cloneProgressLinesTellTheirShareOfTheWhole(line: String, share: Double) throws {
        let read = try #require(PlaceGitOutput.cloneShare(of: line))
        #expect(abs(read - share) < 0.0001)
    }

    @Test
    func linesWithoutAShareTellNone() {
        #expect(PlaceGitOutput.cloneShare(of: "Cloning into '/home/dev/projects/sundial'...") == nil)
        #expect(PlaceGitOutput.cloneShare(of: "remote: Enumerating objects: 10850, done.") == nil)
    }

    @Test
    func progressRedrawnWithACarriageReturnGivesALineEachTime() {
        var pending = Array("Receiving objects:  1% (1/100)\rReceiving objects:  2% (2/100)\rReceiving".utf8)
        #expect(
            PlaceGitOutput.takeLines(from: &pending) == [
                "Receiving objects:  1% (1/100)", "Receiving objects:  2% (2/100)",
            ]
        )
        #expect(pending == Array("Receiving".utf8))
        pending += Array(" objects: 100% (100/100), done.\n".utf8)
        #expect(PlaceGitOutput.takeLines(from: &pending) == ["Receiving objects: 100% (100/100), done."])
        #expect(pending.isEmpty)
    }
}
