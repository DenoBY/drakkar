import DrakkarModel
import Foundation
import Testing

struct ProjectRootTests {
    private let repository = "/work/shop"

    private func root(of directory: String, markers: Set<String>) -> String {
        ProjectRoot.resolve(directory: directory, repositoryRoot: repository) { markers.contains($0) }
    }

    @Test("A workspace of a folder of several repositories is rooted at a marker inside it, else at itself")
    func workspaceOfSeveralRepositories() {
        let workspace = "/home/.drakkar/worktrees/shop-1a2b/ws-1"
        let markers: Set = ["\(repository)/backend", "\(workspace)/backend"]
        let resolve = { (directory: String) in
            ProjectRoot.resolve(directory: directory, repositoryRoot: workspace) { markers.contains($0) }
        }
        #expect(resolve("\(workspace)/backend/app/Http") == "\(workspace)/backend")
        #expect(resolve("\(workspace)/frontend/src") == workspace)
        #expect(root(of: "\(repository)/backend/app/Http", markers: markers) == "\(repository)/backend")
    }

    @Test("A vendor package belongs to the project that installed it, not to its own composer.json")
    func vendorFile() {
        let markers: Set = [repository, "\(repository)/vendor/laravel/framework"]
        #expect(
            root(of: "\(repository)/vendor/laravel/framework/src/Illuminate/Support", markers: markers) == repository
        )
    }

    @Test("A nested node_modules and a virtualenv resolve to the outer project")
    func nestedDependencies() {
        let markers: Set = [
            "\(repository)/web", "\(repository)/web/node_modules/a", "\(repository)/web/node_modules/a/node_modules/b",
        ]
        #expect(
            root(of: "\(repository)/web/node_modules/a/node_modules/b/lib", markers: markers) == "\(repository)/web"
        )
        let python: Set = [repository, "\(repository)/.venv/lib/python3.12/site-packages/requests"]
        #expect(
            root(of: "\(repository)/.venv/lib/python3.12/site-packages/requests/adapters", markers: python)
                == repository
        )
    }

    @Test("A monorepo package keeps its own root, and so do its own dependencies")
    func nestedProject() {
        let markers: Set = [repository, "\(repository)/packages/api", "\(repository)/packages/api/vendor/acme/lib"]
        #expect(root(of: "\(repository)/packages/api/src/Http", markers: markers) == "\(repository)/packages/api")
        #expect(
            root(of: "\(repository)/packages/api/vendor/acme/lib/src", markers: markers) == "\(repository)/packages/api"
        )
    }

    @Test("Without a dependency folder the nearest marker wins; outside the repository the repository root does")
    func nearestAndOutside() {
        #expect(
            root(of: "\(repository)/tools/cli/src", markers: [repository, "\(repository)/tools/cli"])
                == "\(repository)/tools/cli"
        )
        #expect(root(of: "\(repository)/src", markers: []) == repository)
        #expect(root(of: "/usr/lib/php", markers: ["/usr/lib/php"]) == repository)
        #expect(root(of: "/work/shop-old/src", markers: ["/work/shop-old"]) == repository)
    }

    @Test(
        "The folder above a path is the one Foundation gives",
        arguments: ["/", "/a", "/a/b", "/a/b/", "/a/b.c/d", "//a"]
    )
    func parentAsFoundation(path: String) {
        #expect(ProjectRoot.parent(of: path) == (path as NSString).deletingLastPathComponent)
    }
}
