import DrakkarCore
import Foundation
import Testing

struct TreeSizeParserTests {
    @Test("ls-tree -r -l -z: every entry counts, file sizes add up, a submodule adds no bytes")
    func treeSize() {
        let output =
            "100644 blob 3b18e512dba79e4c8300dd08aeb37f8e728b8dad      12\tREADME.md\0"
            + "100755 blob 1f0a3b18e512dba79e4c8300dd08aeb37f8e728b    2048\tbin/a tool\0"
            + "160000 commit 9e4c8300dd08aeb37f8e728b8dad3b18e512dba7       -\tvendor/lib\0"
        #expect(GitParser.treeSize(output) == GitTreeSize(files: 3, bytes: 2060))
        #expect(GitParser.treeSize("") == GitTreeSize(files: 0, bytes: 0))
        #expect(GitParser.treeSize("garbage\0") == GitTreeSize(files: 1, bytes: 0))
    }
}
