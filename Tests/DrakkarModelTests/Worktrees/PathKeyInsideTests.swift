import DrakkarModel
import Testing

@Suite("Path inside a folder")
struct PathKeyInsideTests {
    @Test("A folder holds itself and what lies under it, not a sibling whose name starts the same")
    func components() {
        #expect(PathKey.isWithin("/a/b", "/a/b"))
        #expect(PathKey.isWithin("/a/b/c.txt", "/a/b"))
        #expect(!PathKey.isWithin("/a/bc", "/a/b"))
        #expect(!PathKey.isWithin("/a/bc/d", "/a/b"))
        #expect(!PathKey.isWithin("/a", "/a/b"))
        #expect(!PathKey.isWithin("/x/b", "/a/b"))
    }

    @Test("Strictly inside leaves out the folder itself")
    func strictly() {
        #expect(PathKey.isStrictlyInside("/a/b/c", "/a/b"))
        #expect(!PathKey.isStrictlyInside("/a/b", "/a/b"))
        #expect(!PathKey.isStrictlyInside("/a/b/", "/a/b"))
        #expect(!PathKey.isStrictlyInside("/a/bc", "/a/b"))
        #expect(PathKey.isStrictlyInside("/a", "/"))
        #expect(!PathKey.isStrictlyInside("/", "/"))
    }

    @Test("The root holds every absolute path and no relative one")
    func root() {
        #expect(PathKey.isWithin("/", "/"))
        #expect(PathKey.isWithin("/etc/passwd", "/"))
        #expect(PathKey.isWithin("/a", "//"))
        #expect(!PathKey.isWithin("a", "/"))
    }

    @Test("Trailing and repeated slashes do not count on either side")
    func slashes() {
        #expect(PathKey.isWithin("/a/b/", "/a/b"))
        #expect(PathKey.isWithin("/a/b", "/a/b/"))
        #expect(PathKey.isWithin("/a/b//c", "/a//b/"))
        #expect(!PathKey.isWithin("/a/bc/", "/a/b/"))
        #expect(PathKey.isWithin("web/x", "web/"))
    }

    @Test("A `.` step does not count")
    func dot() {
        #expect(PathKey.isWithin("/a/./b/c", "/a/b"))
        #expect(PathKey.isWithin("/a/b/.", "/a/b"))
        #expect(!PathKey.isStrictlyInside("/a/b/.", "/a/b"))
        #expect(PathKey.isWithin("./a/b", "a"))
    }

    @Test("A `..` step on either side puts the path in no folder, so it never climbs out")
    func dotDot() {
        #expect(!PathKey.isWithin("/a/b/../../etc/passwd", "/a/b"))
        #expect(!PathKey.isWithin("/a/b/../b/c", "/a/b"))
        #expect(!PathKey.isWithin("/a/b/..", "/a/b"))
        #expect(!PathKey.isWithin("/a/b/c", "/a/../a/b"))
        #expect(!PathKey.isWithin("../x", "a"))
        #expect(!PathKey.isWithin("a/../../x", "a"))
        #expect(PathKey.isWithin("/a/b/..c", "/a/b"))
    }

    @Test("Names compare as text: an accent written as one character or two is the same name")
    func unicode() {
        let composed = "/Users/dev/caf\u{E9}"
        let decomposed = "/Users/dev/cafe\u{301}"
        #expect(PathKey.isWithin(decomposed + "/a.txt", composed))
        #expect(PathKey.relative(composed + "/\u{1F600}/b", to: decomposed) == "\u{1F600}/b")
        #expect(!PathKey.isWithin("/Users/dev/cafe/a", composed))
    }

    @Test("A relative path never lies in an absolute folder, nor the other way round")
    func relativeAndAbsolute() {
        #expect(PathKey.isWithin("a/b", "a"))
        #expect(!PathKey.isWithin("a/b", "/a"))
        #expect(!PathKey.isWithin("/a/b", "a"))
    }

    @Test("An empty string is no path: it holds nothing and lies in nothing")
    func empty() {
        #expect(!PathKey.isWithin("", ""))
        #expect(!PathKey.isWithin("a", ""))
        #expect(!PathKey.isWithin("/a", ""))
        #expect(!PathKey.isWithin("", "/"))
        #expect(PathKey.relative("", to: "a") == nil)
    }

    @Test("The relative path is the rest as spelled; empty for the folder itself, nil outside")
    func relative() {
        #expect(PathKey.relative("/a/b/c/d.txt", to: "/a/b") == "c/d.txt")
        #expect(PathKey.relative("/a/b/c/", to: "/a/b/") == "c/")
        #expect(PathKey.relative("/a/b//c", to: "/a/b") == "c")
        #expect(PathKey.relative("/a/b", to: "/a/b/") == "")
        #expect(PathKey.relative("/etc/hosts", to: "/") == "etc/hosts")
        #expect(PathKey.relative("/a/bc", to: "/a/b") == nil)
        #expect(PathKey.relative("/a/b/../c", to: "/a/b") == nil)
        #expect(PathKey.relative(".claude/a/b.md", to: ".claude/a") == "b.md")
    }

    @Test("A path inside home or home itself reads from ~; a path elsewhere or a home at the root stays whole")
    func tilde() {
        #expect(PathKey.tilde("/Users/dev/Projects/x", home: "/Users/dev") == "~/Projects/x")
        #expect(PathKey.tilde("/Users/dev/Projects/x", home: "/Users/dev/") == "~/Projects/x")
        #expect(PathKey.tilde("/Users/dev", home: "/Users/dev") == "~")
        #expect(PathKey.tilde("/Users/devops/x", home: "/Users/dev") == "/Users/devops/x")
        #expect(PathKey.tilde("/etc/hosts", home: "/") == "/etc/hosts")
        #expect(PathKey.tilde("/etc/hosts", home: "") == "/etc/hosts")
    }
}
