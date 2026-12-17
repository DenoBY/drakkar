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

    @Test("A plainly spelled folder still meets a path's steps, dot names and longer names at its edge")
    func plainFolder() {
        #expect(PathKey.isWithin("/a//b/c", "/a/b"))
        #expect(PathKey.isWithin("/a/b/./c", "/a/b"))
        #expect(PathKey.relative("/a/b/./c", to: "/a/b") == "c")
        #expect(PathKey.isWithin("/a/b/.git/x", "/a/b"))
        #expect(PathKey.isWithin("/a/.claude/x", "/a/.claude"))
        #expect(!PathKey.isWithin("/a/.git/x", "/a/.claude"))
        #expect(!PathKey.isWithin("/a/.b/c", "/a/b"))
        #expect(!PathKey.isWithin("/a/b.txt", "/a/b"))
        #expect(!PathKey.isWithin("/a/b/c", "/a/bc"))
        #expect(!PathKey.isWithin("/a/b", "/a/b/c"))
        #expect(!PathKey.isWithin("/a/b/..", "/a/b"))
        #expect(PathKey.isWithin("/a/\u{212A}/x", "/a/K"))
        #expect(!PathKey.isWithin("/private/var/x", "/var"))
        #expect(!PathKey.isWithin("/var/x", "/private/var"))
    }

    @Test("Containment agrees with comparing whole components as text, for every pair of spellings")
    func agreesWithComponents() {
        let plain = ["/", "/a", "/a/b", "/a/bc", "/a/b/c", "/a/.b", "/a/b/.c", "/a/b/..c", "a", "a/b"]
        let steps = ["/a/", "/a//b", "/a/b/", "/a/./b", "/a/b/.", "/a/b/..", "/a/../a/b", "/a/b//c", "./a/b"]
        let text = ["/a/caf\u{E9}", "/a/cafe\u{301}/x", "/a/K", "/a/\u{212A}"]
        let spellings = plain + steps + text
        for path in spellings {
            for folder in spellings {
                #expect(PathKey.isWithin(path, folder) == Self.isWithin(path, folder), "\(path) in \(folder)")
            }
        }
    }

    @Test("Folders find the longest one a path lies in, as isWithin does, plain or not")
    func folders() {
        let spellings = ["/a", "/a/b", "/a/b/c/", "/a//d", "/a/caf\u{E9}", "/x/K", "/var/x"]
        let folders = PathKey.Folders(spellings)
        let paths = [
            "/a/b/c/d", "/a/b/c", "/a/b", "/a/bc", "/a/d/e", "/a/cafe\u{301}/x", "/x/\u{212A}/y", "/x/K", "/x/Ky",
            "/private/var/x/y", "/var/x/", "/a/b/../../z", "/z", "a/b",
        ]
        for path in paths {
            let expected = spellings.filter { PathKey.isWithin(path, $0) }.max { $0.count < $1.count }
            #expect(folders.holding(path) == expected, "\(path)")
        }
        #expect(folders.holding("/a/b/c/d") == "/a/b/c/")
        #expect(PathKey.Folders([]).holding("/a") == nil)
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

    /// The model the checks follow: components without empty ones and `.`, compared as text; `..` anywhere puts
    /// the path in no folder.
    private static func isWithin(_ path: String, _ folder: String) -> Bool {
        guard !path.isEmpty, !folder.isEmpty, path.hasPrefix("/") == folder.hasPrefix("/") else { return false }
        func parts(_ text: String) -> [String]? {
            let parts = text.split(separator: "/").map(String.init).filter { $0 != "." }
            return parts.contains("..") ? nil : parts
        }
        guard let inner = parts(path), let outer = parts(folder) else { return false }
        return inner.count >= outer.count && Array(inner.prefix(outer.count)) == outer
    }
}
