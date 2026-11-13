import DrakkarCore
import DrakkarModel
import Testing

struct FileOperationFilterTests {
    private func covers(
        _ glob: String,
        _ path: String,
        isFolder: Bool = false,
        ignoreCase: Bool = false
    ) -> Bool {
        FileOperationFilter(glob: glob, ignoreCase: ignoreCase).matches(path: path, isFolder: isFolder)
    }

    @Test("The filters of typescript-language-server: its source files, and any folder")
    func typescriptServer() {
        let files = FileOperationFilter(scheme: "file", glob: "**/*.{ts,js,jsx,tsx,mjs,mts,cjs,cts}", kind: .file)
        let folders = FileOperationFilter(scheme: "file", glob: "**", kind: .folder)
        #expect(files.matches(path: "/project/src/b.ts", isFolder: false))
        #expect(files.matches(path: "/b.mts", isFolder: false))
        #expect(!files.matches(path: "/project/src/b.py", isFolder: false))
        #expect(!files.matches(path: "/project/src.ts", isFolder: true))
        #expect(folders.matches(path: "/project/src", isFolder: true))
        #expect(!folders.matches(path: "/project/src/b.ts", isFolder: false))
    }

    @Test("`**` takes any number of segments, none included")
    func anyDepth() {
        #expect(covers("**", "/a/b/c"))
        #expect(covers("**/c", "/c"))
        #expect(covers("**/c", "/a/b/c"))
        #expect(covers("/a/**/c", "/a/c"))
        #expect(covers("/a/**/c", "/a/x/y/c"))
        #expect(covers("/a/**", "/a/x/y"))
        #expect(!covers("/a/**/c", "/b/x/c"))
    }

    @Test("`*` and `?` stay inside one segment; the whole path must match")
    func oneSegment() {
        #expect(covers("/a/*.ts", "/a/b.ts"))
        #expect(!covers("/a/*.ts", "/a/x/b.ts"))
        #expect(covers("/a/?.ts", "/a/b.ts"))
        #expect(!covers("/a/?.ts", "/a/bb.ts"))
        #expect(!covers("/?/b", "/x/y/b"))
        #expect(!covers("*.ts", "/a/b.ts"))
        #expect(covers("**/*", "/a/.hidden"))
        #expect(covers("**/a*b*c", "/x/abc"))
    }

    @Test("`{a,b}` groups, nested ones and ones with a slash; a `{` that never closes is itself")
    func groups() {
        #expect(covers("**/*.{ts,js}", "/a.js"))
        #expect(!covers("**/*.{ts,js}", "/a.py"))
        #expect(covers("/{src,lib/x}/a", "/lib/x/a"))
        #expect(covers("/{a,{b,c}}/d", "/c/d"))
        #expect(covers("/x{,y}", "/x"))
        #expect(covers("/{a}", "/a"))
        #expect(covers("/{a", "/{a"))
    }

    @Test("`[…]` holds characters and ranges, `!` negates; a `[` that never closes is itself")
    func characterSets() {
        #expect(covers("/[abc].ts", "/b.ts"))
        #expect(!covers("/[abc].ts", "/d.ts"))
        #expect(covers("/[a-c]x", "/bx"))
        #expect(!covers("/[a-c]x", "/dx"))
        #expect(covers("/[!a-c]x", "/dx"))
        #expect(!covers("/[!a-c]x", "/bx"))
        #expect(covers("/[]a]x", "/]x"))
        #expect(covers("/[a-]x", "/-x"))
        #expect(!covers("/[z-a]x", "/bx"))
        #expect(covers("/[a", "/[a"))
    }

    @Test("`ignoreCase` folds pattern and path; without it case counts")
    func ignoringCase() {
        #expect(!covers("**/*.TS", "/a.ts"))
        #expect(covers("**/*.TS", "/a.ts", ignoreCase: true))
        #expect(covers("**/[A-C].ts", "/b.TS", ignoreCase: true))
    }

    @Test("`matches` narrows to files or folders; without it both count")
    func kinds() {
        #expect(FileOperationFilter(glob: "**", kind: .file).matches(path: "/a", isFolder: false))
        #expect(!FileOperationFilter(glob: "**", kind: .file).matches(path: "/a", isFolder: true))
        #expect(FileOperationFilter(glob: "**", kind: .folder).matches(path: "/a", isFolder: true))
        #expect(!FileOperationFilter(glob: "**", kind: .folder).matches(path: "/a", isFolder: false))
        #expect(FileOperationFilter(glob: "**").matches(path: "/a", isFolder: true))
        #expect(FileOperationFilter(glob: "**").matches(path: "/a", isFolder: false))
    }

    @Test("A scheme other than `file` covers nothing on the disk; no scheme covers it")
    func schemes() {
        #expect(FileOperationFilter(scheme: "file", glob: "**").matches(path: "/a", isFolder: false))
        #expect(FileOperationFilter(scheme: "FILE", glob: "**").matches(path: "/a", isFolder: false))
        #expect(FileOperationFilter(glob: "**").matches(path: "/a", isFolder: false))
        #expect(!FileOperationFilter(scheme: "untitled", glob: "**").matches(path: "/a", isFolder: false))
    }

    @Test("A kind it does not know covers both; an entry without a glob is dropped")
    func reading() {
        let unknown: JSONValue = ["pattern": ["glob": "**", "matches": "symlink"]]
        #expect(FileOperationFilter(json: unknown) == FileOperationFilter(glob: "**"))
        let insensitive: JSONValue = ["pattern": ["glob": "**", "options": ["ignoreCase": true]]]
        #expect(FileOperationFilter(json: insensitive) == FileOperationFilter(glob: "**", ignoreCase: true))
        #expect(FileOperationFilter(json: ["pattern": ["matches": "file"]]) == nil)
        #expect(FileOperationFilter(json: ["scheme": "file"]) == nil)
    }

    @Test("Patterns built to blow up end quickly and cover nothing or the right thing")
    func hostilePatterns() {
        let doubling = String(repeating: "{a,b}", count: 40)
        #expect(!covers(doubling, "/ab"))
        let stars = "/" + String(repeating: "a*", count: 200) + "b"
        #expect(!covers(stars, "/" + String(repeating: "a", count: 200)))
        let depths = String(repeating: "**/", count: 200) + "c"
        #expect(covers(depths, "/a/b/c"))
    }
}
