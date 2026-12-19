import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

struct WorktreeLocationTests {
    let home = URL(filePath: "/Users/me", directoryHint: .isDirectory)

    @Test("Location setting: absolute, home-relative and in-repository")
    func root() {
        #expect(
            WorktreeLocation.root(setting: "~/.drakkar/worktrees", home: home)?.path(percentEncoded: false)
                == "/Users/me/.drakkar/worktrees/"
        )
        #expect(
            WorktreeLocation.root(setting: " /Volumes/fast/wt ", home: home)?.path(percentEncoded: false)
                == "/Volumes/fast/wt/"
        )
        #expect(WorktreeLocation.root(setting: "~", home: home) == home)
        #expect(WorktreeLocation.root(setting: "~/", home: home) == home)
        #expect(WorktreeLocation.root(setting: "~/a/../wt", home: home)?.path(percentEncoded: false) == "/Users/me/wt/")
        #expect(WorktreeLocation.root(setting: "~me/wt", home: home) == nil)
        #expect(WorktreeLocation.root(setting: ".worktrees", home: home) == nil)
        #expect(WorktreeLocation.root(setting: "", home: home) == nil)
    }

    @Test("Repository key: sanitized name and a stable hash of the common dir")
    func repoKey() {
        let commonDir = URL(filePath: "/Users/me/My Repo/.git", directoryHint: .isDirectory)
        let key = WorktreeLocation.repoKey(name: "My Repo", commonDir: commonDir)
        #expect(key.hasPrefix("My-Repo-"))
        #expect(key.count == "My-Repo-".count + 8)
        // A trailing slash on the common dir does not change the key.
        #expect(WorktreeLocation.repoKey(name: "My Repo", commonDir: URL(filePath: "/Users/me/My Repo/.git")) == key)
        #expect(WorktreeLocation.repoKey(name: "My Repo", commonDir: URL(filePath: "/Users/you/My Repo/.git")) != key)
        #expect(WorktreeLocation.repoKey(name: ".hidden", commonDir: commonDir).hasPrefix("hidden-"))
        #expect(WorktreeLocation.repoKey(name: "проект", commonDir: commonDir).hasPrefix("------"))
    }

    @Test("Workspace folders")
    func paths() {
        let root = URL(filePath: "/Users/me/.drakkar/worktrees", directoryHint: .isDirectory)
        #expect(
            WorktreeLocation.workspacePath(root: root, key: "repo-0011aabb", name: "ws-4").path(percentEncoded: false)
                == "/Users/me/.drakkar/worktrees/repo-0011aabb/ws-4/"
        )
    }

    @Test("FNV-1a matches the reference vectors")
    func fnv() {
        #expect(FNV1a.hex32("") == "811c9dc5")
        #expect(FNV1a.hex32("a") == "e40c292c")
        #expect(FNV1a.hex64("") == "cbf29ce484222325")
        #expect(FNV1a.hex64("a") == "af63dc4c8601ec8c")
    }

    @Test("A Location inside the repository is its folder there, with links followed as far as they exist")
    func rootFolderInside() throws {
        let temp = try TempFolder()
        let project = temp.url.appending(path: "shop", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let layout = { (root: URL?) in WorktreeLayout(root: root, repoKey: "shop-1a2b") }
        #expect(layout(nil).rootFolder(inside: project) == nil)
        #expect(layout(project.appending(path: "wt")).rootFolder(inside: project) == "wt")
        #expect(layout(project.appending(path: "wt/inner")).rootFolder(inside: project) == "wt/inner")
        #expect(layout(project.appending(path: "wt/../other")).rootFolder(inside: project) == "other")
        #expect(layout(project).rootFolder(inside: project) == nil)
        #expect(layout(temp.url.appending(path: "shopping/wt")).rootFolder(inside: project) == nil)
        #expect(layout(project.appending(path: "../shop2/wt")).rootFolder(inside: project) == nil)

        let link = temp.url.appending(path: "linked")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: project)
        let throughLink = URL(filePath: link.path(percentEncoded: false), directoryHint: .isDirectory)
        #expect(layout(project.appending(path: "wt")).rootFolder(inside: throughLink) == "wt")
        #expect(layout(throughLink.appending(path: "wt")).rootFolder(inside: project) == "wt")
    }

    #if canImport(Darwin)
        @Test("/var and /private/var name the same folder")
        func rootFolderUnderPrivate() throws {
            let temp = try TempFolder()
            let real = temp.url.path(percentEncoded: false)
            try #require(real.hasPrefix("/private/var/"))
            let project = URL(filePath: real, directoryHint: .isDirectory)
            let spelledShort = URL(filePath: String(real.dropFirst("/private".count)), directoryHint: .isDirectory)
            let layout = WorktreeLayout(root: spelledShort.appending(path: "wt"), repoKey: "shop-1a2b")
            #expect(layout.rootFolder(inside: project) == "wt")
        }
    #endif
}
