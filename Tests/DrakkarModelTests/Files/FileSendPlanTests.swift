import DrakkarModel
import Testing

/// Send to <machine> of the Files tree: what a send adds, replaces and leaves, and the paths it takes.
struct FileSendPlanTests {
    private func file(_ path: String, _ sha: String, size: Int = 4, executable: Bool = false) -> SentFile {
        SentFile(path: path, size: size, sha256: sha, isExecutable: executable)
    }

    @Test func aFileTheOtherMachineLacksIsAddedOneThatDiffersReplacedOneTheSameLeft() {
        let sent = [
            file(".drakkar/workspace/teardown.sh", "t2", executable: true),
            file(".drakkar/workspace/setup.sh", "s2", executable: true),
            file(".drakkar/workspace/workspace.json", "w"),
            file(".drakkar/workspace/full-setup.sh", "f", executable: true),
        ]
        let there = [
            file(".drakkar/workspace/setup.sh", "s1", executable: true),
            file(".drakkar/workspace/teardown.sh", "t1", executable: true),
            file(".drakkar/workspace/workspace.json", "w"),
        ]
        let plan = FileSendPlan(sending: sent, over: there)
        #expect(plan.added.map(\.path) == [".drakkar/workspace/full-setup.sh"])
        #expect(plan.replaced.map(\.file.path) == [".drakkar/workspace/setup.sh", ".drakkar/workspace/teardown.sh"])
        #expect(plan.replaced.map(\.current.sha256) == ["s1", "t1"])
        #expect(plan.same.map(\.path) == [".drakkar/workspace/workspace.json"])
        #expect(!plan.isAlreadyThere)
        // A file added expects nothing there, one replaced the bytes the comparison saw.
        #expect(
            plan.writes.map(\.file.path) == [
                ".drakkar/workspace/full-setup.sh", ".drakkar/workspace/setup.sh", ".drakkar/workspace/teardown.sh",
            ]
        )
        #expect(
            plan.writes.map(\.expected) == [
                .missing, .bytes(count: 4, sha256: "s1"), .bytes(count: 4, sha256: "t1"),
            ]
        )
    }

    @Test func onlyTheExecutableBitDifferingReplacesTheFile() {
        let plan = FileSendPlan(
            sending: [file("setup.sh", "s", executable: true)],
            over: [file("setup.sh", "s", executable: false)]
        )
        #expect(plan.replaced.map(\.file.path) == ["setup.sh"])
        #expect(plan.added.isEmpty && plan.same.isEmpty)
    }

    @Test func everyFileTheSameSendsNothing() {
        let files = [file("a.txt", "a"), file("b/c.txt", "c", executable: true)]
        let plan = FileSendPlan(sending: files, over: files)
        #expect(plan.isAlreadyThere)
        #expect(plan.writes.isEmpty)
        #expect(plan.same.count == 2)
    }

    @Test func aPathStaysInsideTheProject() {
        #expect(FileSendPath.parts(of: ".drakkar/workspace")?.map(String.init) == [".drakkar", "workspace"])
        #expect(FileSendPath.parts(of: "setup.sh")?.map(String.init) == ["setup.sh"])
        for path in ["", "/etc/passwd", "../secrets", "a/../../b", "a/./b", "a//b", "a/", "."] {
            #expect(FileSendPath.parts(of: path) == nil, "\(path)")
        }
        #expect(FileSendPath.isLeftOut(".git"))
        #expect(!FileSendPath.isLeftOut(".github"))
    }

    @Test func aResolvedPathIsInsideTheRootOnlyBelowIt() {
        #expect(FileSendPath.contains("/home/dev/sundial", "/home/dev/sundial"))
        #expect(FileSendPath.contains("/home/dev/sundial", "/home/dev/sundial/.drakkar/workspace"))
        #expect(FileSendPath.contains("/home/dev/sundial/", "/home/dev/sundial/a"))
        #expect(!FileSendPath.contains("/home/dev/sundial", "/home/dev/sundial-old/a"))
        #expect(!FileSendPath.contains("/home/dev/sundial", "/home/dev"))
        #expect(!FileSendPath.contains("/home/dev/sundial", "/etc/passwd"))
    }
}
