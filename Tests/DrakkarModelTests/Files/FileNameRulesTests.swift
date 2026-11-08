import DrakkarModel
import Testing

struct FileNameRulesTests {
    private func rename(
        _ name: String,
        current: String = "conn.py",
        siblings: Set<String> = ["conn.py", "link.py"],
        folder: String? = "daemon"
    ) -> FileNameCheck {
        FileNameRules.rename(name, current: current, siblings: siblings, folder: folder)
    }

    private func newFile(
        _ path: String,
        siblings: Set<String> = ["link.py", "api"],
        folders: Set<String> = ["api"],
        folder: String? = "daemon"
    ) -> FileNameCheck {
        FileNameRules.newFile(path, siblings: siblings, folders: folders, folder: folder)
    }

    @Test("Rename: empty, blank or unchanged disables the button and says nothing")
    func renameIncomplete() {
        #expect(rename("") == .incomplete)
        #expect(rename("   ") == .incomplete)
        #expect(rename("conn.py") == .incomplete)
        #expect(rename(" conn.py ") == .incomplete)
    }

    @Test("Rename: a free name is fine; spaces around it do not count")
    func renameValid() {
        #expect(rename("wire.py") == .valid)
        #expect(rename(" wire.py ").isValid)
    }

    @Test("Rename: a slash and the two dot names are refused with the name set apart")
    func renameRefused() throws {
        let slash = try #require(rename("a/b").problem)
        #expect(slash.text == "A name cannot contain /")
        #expect(slash.parts == [.words("A name cannot contain "), .name("/")])
        let dot = try #require(rename(".").problem)
        #expect(dot.text == ". cannot be a name")
        #expect(dot.parts == [.name("."), .words(" cannot be a name")])
        #expect(rename("..").problem?.text == ".. cannot be a name")
    }

    @Test("Rename: a taken name says where, except in the root")
    func renameTaken() throws {
        let taken = try #require(rename("link.py").problem)
        #expect(taken.text == "link.py already exists in daemon")
        #expect(taken.parts == [.name("link.py"), .words(" already exists in "), .name("daemon")])
        let inRoot = try #require(rename("link.py", folder: nil).problem)
        #expect(inRoot.text == "link.py already exists")
        #expect(inRoot.parts == [.name("link.py"), .words(" already exists")])
    }

    @Test("Rename: a name taken in another case is taken; it is reported as typed")
    func renameTakenInAnotherCase() {
        #expect(rename("LINK.py").problem?.text == "LINK.py already exists in daemon")
    }

    @Test("Rename: its own name in another case is a rename")
    func renameOwnCase() {
        #expect(rename("Conn.py") == .valid)
        #expect(rename("CONN.PY", siblings: ["link.py"]) == .valid)
    }

    @Test("Rename: on a case-sensitive disk a neighbour differing from it only in case still counts")
    func renameOwnCaseWithNeighbour() {
        #expect(
            rename("Conn.py", siblings: ["conn.py", "Conn.py"]).problem?.text == "Conn.py already exists in daemon"
        )
    }

    @Test("New file: empty or blank disables the button and says nothing")
    func newFileIncomplete() {
        #expect(newFile("") == .incomplete)
        #expect(newFile("  ") == .incomplete)
    }

    @Test("New file: `.` and a trailing slash are on the way to a name")
    func newFileOnTheWay() {
        #expect(newFile(".") == .incomplete)
        #expect(newFile("a/") == .incomplete)
        #expect(newFile("a/.") == .incomplete)
        #expect(newFile(".env") == .valid)
    }

    @Test("New file: a name or a path through new folders is fine")
    func newFileValid() {
        #expect(newFile("wire.py") == .valid)
        #expect(newFile("a/b/wire.py") == .valid)
        #expect(newFile(" wire.py ").isValid)
    }

    @Test("New file: a path from the root and a step up are refused with the sign set apart")
    func newFileRefused() throws {
        let absolute = try #require(newFile("/etc/passwd").problem)
        #expect(absolute.text == "A path cannot start with /")
        #expect(absolute.parts == [.words("A path cannot start with "), .name("/")])
        let up = try #require(newFile("a/../b").problem)
        #expect(up.text == "A path cannot contain ..")
        #expect(up.parts == [.words("A path cannot contain "), .name("..")])
        #expect(newFile("../b").problem?.text == "A path cannot contain ..")
        #expect(newFile("..").problem?.text == "A path cannot contain ..")
        #expect(newFile("a..b/c").isValid)
    }

    @Test("New file: a taken name says where, except in the root, whatever its case")
    func newFileTaken() {
        #expect(newFile("link.py").problem?.text == "link.py already exists in daemon")
        #expect(newFile("LINK.py").problem?.text == "LINK.py already exists in daemon")
        #expect(newFile("link.py", folder: nil).problem?.text == "link.py already exists")
    }

    @Test("New file: a folder's name alone is taken")
    func newFileNamedLikeFolder() {
        #expect(newFile("api").problem?.text == "api already exists in daemon")
    }

    @Test("New file: a path through a folder goes inside it, whatever the case")
    func newFileInsideFolder() {
        #expect(newFile("api/new.py") == .valid)
        #expect(newFile("API/new.py") == .valid)
    }

    @Test("New file: a path through a file names the file as taken")
    func newFileThroughFile() throws {
        let taken = try #require(newFile("link.py/new.py").problem)
        #expect(taken.text == "link.py already exists in daemon")
        #expect(taken.parts == [.name("link.py"), .words(" already exists in "), .name("daemon")])
    }
}
