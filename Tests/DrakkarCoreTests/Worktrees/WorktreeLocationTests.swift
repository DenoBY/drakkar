import DrakkarCore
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

    @Test("Workspace and linked workspace folders")
    func paths() {
        let root = URL(filePath: "/Users/me/.drakkar/worktrees", directoryHint: .isDirectory)
        #expect(
            WorktreeLocation.workspacePath(root: root, key: "repo-0011aabb", name: "ws-4").path(percentEncoded: false)
                == "/Users/me/.drakkar/worktrees/repo-0011aabb/ws-4/"
        )
        #expect(
            WorktreeLocation.linkPath(root: root, linkName: "ws-3", repoName: "frontend").path(percentEncoded: false)
                == "/Users/me/.drakkar/worktrees/links/ws-3/frontend/"
        )
    }

    @Test("FNV-1a matches the reference vectors")
    func fnv() {
        #expect(FNV1a.hex32("") == "811c9dc5")
        #expect(FNV1a.hex32("a") == "e40c292c")
        #expect(FNV1a.hex64("") == "cbf29ce484222325")
        #expect(FNV1a.hex64("a") == "af63dc4c8601ec8c")
    }
}
