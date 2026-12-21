import DrakkarModel
import Foundation
import Testing

@Suite("Path spellings and keys")
struct PathKeyTests {
    @Test("A plain path drops trailing slashes and keeps the root")
    func plain() {
        #expect(PathKey.plain("/a/b/") == "/a/b")
        #expect(PathKey.plain("/a/b//") == "/a/b")
        #expect(PathKey.plain("//") == "/")
        #expect(PathKey.plain("/a/b") == "/a/b")
        #expect(PathKey.plain("/") == "/")
        #expect(PathKey.plain("") == "")
        #expect(PathKey.plain(URL(filePath: "/a/b", directoryHint: .isDirectory)) == "/a/b")
    }

    @Test("A standard path takes out dot steps by the text, keeps the root and follows no link")
    func standard() {
        #expect(PathKey.standard(URL(filePath: "/a/./b/../c/", directoryHint: .isDirectory)) == "/a/c")
        #expect(PathKey.standard(URL(filePath: "/", directoryHint: .isDirectory)) == "/")
        #expect(PathKey.standard(URL(filePath: "/private/var/x")) == "/private/var/x")
    }

    @Test("A lexical path takes out repeated slashes and dot steps by the text, from the root")
    func lexical() {
        #expect(PathKey.lexical("/a/./b//c/../d") == "/a/b/d")
        #expect(PathKey.lexical("/../a") == "/a")
        #expect(PathKey.lexical("/a/b/") == "/a/b")
        #expect(PathKey.lexical("/") == "/")
        #expect(PathKey.lexical("a/b") == "/a/b")
    }

    @Test("A leading ~ reads as the home given, ~user and a ~ further in do not")
    func expandingTilde() {
        #expect(PathKey.expandingTilde("~", home: "/Users/dev/") == "/Users/dev")
        #expect(PathKey.expandingTilde("~/", home: "/Users/dev") == "/Users/dev/")
        #expect(PathKey.expandingTilde("~/a/b", home: "/Users/dev/") == "/Users/dev/a/b")
        #expect(PathKey.expandingTilde("~/a", home: "/") == "/a")
        #expect(PathKey.expandingTilde("~dev/a", home: "/Users/dev") == "~dev/a")
        #expect(PathKey.expandingTilde("/a/~/b", home: "/Users/dev") == "/a/~/b")
        #expect(PathKey.expandingTilde("a", home: "/Users/dev") == "a")
    }

    @Test("On this machine ~name is that user's home, and a name it does not know stays")
    func expandingLocalTilde() throws {
        let entry = try #require(getpwuid(getuid()))
        let name = String(cString: entry.pointee.pw_name)
        let userHome = String(cString: entry.pointee.pw_dir)

        #expect(PathKey.expandingTilde("~\(name)/a/b", localHome: "/Users/dev") == userHome + "/a/b")
        #expect(PathKey.expandingTilde("~\(name)", localHome: "/Users/dev") == userHome)
        #expect(PathKey.expandingTilde("~no-such-user-here/a", localHome: "/Users/dev") == "~no-such-user-here/a")
        #expect(PathKey.expandingTilde("~/a", localHome: "/Users/dev/") == "/Users/dev/a")
        #expect(PathKey.expandingTilde("~", localHome: "/Users/dev") == "/Users/dev")
        #expect(PathKey.expandingTilde("/a/~\(name)", localHome: "/Users/dev") == "/a/~\(name)")
    }

    @Test("A path given as text keys as its folder's URL does")
    func keysOfText() throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.path(percentEncoded: false)

        #expect(PathKey.normalized(PathKey.plain(path)) == PathKey.normalized(folder))
        #expect(PathKey.normalized(path + "/") == PathKey.normalized(folder))
        #expect(PathKey.local(path + "/gone/") == PathKey.local(folder.appending(path: "gone")))
        #expect(PathKey.standard("/a/./b/../c/") == "/a/c")
        #expect(PathKey.standard("/") == "/")
    }

    @Test("Another machine's path keys by its text alone")
    func lexicalURL() {
        #expect(PathKey.lexical(URL(filePath: "/home/./api/../web/", directoryHint: .isDirectory)) == "/home/web")
        #expect(PathKey.lexical(URL(filePath: "/private/tmp")) == "/private/tmp")
        #expect(PathKey.lexical(URL(filePath: "/", directoryHint: .isDirectory)) == "/")
    }

    @Test("Only the folders macOS links into /private lose it")
    func withoutPrivate() {
        #expect(PathKey.withoutPrivate("/private/var/x") == "/var/x")
        #expect(PathKey.withoutPrivate("/private/tmp/x") == "/tmp/x")
        #expect(PathKey.withoutPrivate("/private/etc/hosts") == "/etc/hosts")
        #expect(PathKey.withoutPrivate("/private/data/x") == "/private/data/x")
        #expect(PathKey.withoutPrivate("/var/x") == "/var/x")
    }

    @Test("Folders join with one slash")
    func joined() {
        #expect(PathKey.joined("/a", "b") == "/a/b")
        #expect(PathKey.joined("/a/", "b") == "/a/b")
        #expect(PathKey.joined("/", "b") == "/b")
        #expect(PathKey.joined("/a", "") == "/a")
    }

    @Test("The real path resolves the existing part and keeps the rest, the root included")
    func real() throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let target = folder.appending(path: "target", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let link = folder.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let realTarget = try #require(PathKey.realIfPresent(target))

        #expect(PathKey.real(link) == realTarget)
        #expect(PathKey.real(link.appending(path: "gone/deeper")) == realTarget + "/gone/deeper")
        #expect(PathKey.real(URL(filePath: "/")) == "/")
        #expect(PathKey.real("/") == "/")
        #expect(PathKey.realIfPresent(link.appending(path: "gone")) == nil)
        #expect(PathKey.real(standardizing: link.appending(path: "gone/../x")) == realTarget + "/x")
        #expect(PathKey.real(link.appending(path: "gone/../x")) == realTarget + "/gone/../x")
    }

    @Test("A folder under /var and its /private/var spelling share a key, gone or not")
    func privateKey() throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let real = try #require(PathKey.realIfPresent(folder))
        let given = PathKey.withoutPrivate(real)

        #expect(PathKey.normalized(URL(filePath: real)) == PathKey.normalized(URL(filePath: given)))
        #expect(PathKey.normalized(URL(filePath: real + "/gone")) == PathKey.normalized(URL(filePath: given + "/gone")))
        #expect(PathKey.normalized(URL(filePath: real + "/")) == PathKey.normalized(URL(filePath: given)))
    }

    @Test("A folder of this machine reached through a link keeps its real key once it is gone")
    func goneUnderLink() throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let target = folder.appending(path: "target", directoryHint: .isDirectory)
        let workspace = target.appending(path: "ws", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let link = folder.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let throughLink = link.appending(path: "ws", directoryHint: .isDirectory)
        let whileThere = PathKey.normalized(throughLink)

        try FileManager.default.removeItem(at: workspace)

        #expect(PathKey.local(throughLink) == whileThere)
        #expect(PathKey.local(workspace) == whileThere)
    }

    @Test("Another machine's path not here keys by its text, though a folder above it is a link here")
    func otherMachinePath() {
        #expect(PathKey.normalized(URL(filePath: "/home/dev/projects/api/")) == "/home/dev/projects/api")
        #expect(PathKey.normalized(URL(filePath: "/var/www/api")) == "/var/www/api")
        #expect(PathKey.normalized(URL(filePath: "/private/var/www/api")) == "/var/www/api")
    }

    @Test("A relative path keys by its text")
    func relativeKey() {
        #expect(PathKey.normalized(URL(filePath: "a/./b/", relativeTo: nil)).hasSuffix("a/b"))
    }

    @Test("A server's path shortens under the server's home, not this Mac's")
    func serverHome() {
        let mac = "/Users/dev"
        let server = "/home/dev"
        #expect(PathKey.tilde("/home/dev/projects/api", home: server) == "~/projects/api")
        #expect(PathKey.tilde("/home/dev/projects/api", home: mac) == "/home/dev/projects/api")
        #expect(PathKey.tilde("/home/dev", home: URL(filePath: server, directoryHint: .isDirectory)) == "~")
        #expect(PathKey.tilde("/home/dev/x", home: nil as URL?) == "/home/dev/x")
        #expect(PathKey.tilde("/Users/deno/x", home: "/Users/den") == "/Users/deno/x")
        let folder = URL(filePath: "/home/dev/projects/", directoryHint: .isDirectory)
        #expect(PathKey.tilde(folder, home: URL(filePath: server, directoryHint: .isDirectory)) == "~/projects")
    }

    private static func folder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(
            path: "PathKeyTests-\(UUID().uuidString)",
            directoryHint: .isDirectory
        )
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}
