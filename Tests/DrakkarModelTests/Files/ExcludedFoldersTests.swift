import DrakkarModel
import Foundation
import Testing

@Suite("Excluded folders")
struct ExcludedFoldersTests {
    @Test("A name counts at any depth, /name at the root only, a path is that one folder; the case does not matter")
    func matching() {
        let excluded = ExcludedFolders(patterns: ["node_modules", "/vendor", "storage/app"])
        #expect(excluded.isExcluded("node_modules/"))
        #expect(excluded.isExcluded("web/Node_Modules/react/index.js"))
        #expect(excluded.isExcluded("vendor/autoload.php"))
        #expect(excluded.isExcluded("Vendor/"))
        #expect(!excluded.isExcluded("resources/views/vendor/mail.php"))
        #expect(excluded.isExcluded("storage/app/"))
        #expect(excluded.isExcluded("storage/App/public/a.txt"))
        #expect(!excluded.isExcluded("storage/"))
        #expect(!excluded.isExcluded("web/storage/app/"))
        // A file of the name is no folder.
        #expect(!excluded.isExcluded("vendor"))
        #expect(!excluded.isExcluded("docs/node_modules"))
    }

    @Test("Each repository of a folder of several is a root of its own")
    func roots() {
        let excluded = ExcludedFolders(patterns: ["/vendor", "storage/app"])
        #expect(excluded.isExcluded("web/vendor/x.php", roots: ["web/"]))
        #expect(excluded.isExcluded("web/storage/app/", roots: ["web/"]))
        #expect(!excluded.isExcluded("web/vendor/x.php", roots: []))
        #expect(excluded.pattern(leavingOut: "web/vendor/", roots: ["web/"]) == "/vendor")
    }

    @Test("The built-in folders are an IDE's defaults and nothing of a framework")
    func builtIn() {
        #expect(ExcludedFolders.builtIn.count == 21)
        #expect(ExcludedFolders.standard.isExcluded("ios/Pods/"))
        #expect(ExcludedFolders.standard.isExcluded("DerivedData/"))
        #expect(ExcludedFolders.standard.isExcluded("build/out.js"))
        #expect(!ExcludedFolders.standard.isExcluded("src/build/Builder.swift"))
        for laravel in ["storage/logs/", "storage/framework/views/", "bootstrap/cache/", "public/build/"] {
            #expect(!ExcludedFolders.standard.isExcluded(laravel), "\(laravel)")
        }
        #expect(!ExcludedFolders.standard.isExcluded(".git/"))
    }

    @Test("Settings keep the built-in lines minus the removed ones, the user's own first")
    func settings() {
        let settings = ExcludedFolderSettings(added: ["storage/app", "/tmp"], removedBuiltIns: ["/vendor"])
        #expect(settings.patterns.prefix(2) == ["storage/app", "/tmp"])
        #expect(!settings.patterns.contains("/vendor"))
        #expect(settings.builtIns.count == 20)
        let excluded = ExcludedFolders(settings: settings)
        #expect(!excluded.isExcluded("vendor/"))
        #expect(excluded.isExcluded("tmp/"))
    }

    @Test("A project adds its marks and cancels lines of every project for itself")
    func project() {
        let excluded = ExcludedFolders(
            settings: ExcludedFolderSettings(),
            marked: ["docker/mysql/.db-data", "/storage"],
            cancelled: ["/vendor", "NODE_MODULES/"]
        )
        #expect(excluded.isExcluded("docker/mysql/.db-data/ibdata1"))
        #expect(excluded.isExcluded("storage/app/"))
        #expect(!excluded.isExcluded("vendor/"))
        #expect(!excluded.isExcluded("web/node_modules/"))
        #expect(excluded.isExcluded(".idea/"))
    }

    @Test("A folder's own lines are what Cancel exclusion takes off; inside an excluded folder there are none")
    func ownLines() {
        let excluded = ExcludedFolders(patterns: ["node_modules", "/vendor", "docker/mysql"])
        #expect(excluded.patterns(leavingOutItself: "vendor/") == ["/vendor"])
        #expect(excluded.patterns(leavingOutItself: "web/node_modules/") == ["node_modules"])
        #expect(excluded.patterns(leavingOutItself: "docker/mysql/") == ["docker/mysql"])
        #expect(excluded.patterns(leavingOutItself: "docker/").isEmpty)
        #expect(excluded.patterns(leavingOutItself: "vendor/laravel/").isEmpty)
        #expect(excluded.isInsideExcluded("vendor/laravel/"))
        #expect(!excluded.isInsideExcluded("vendor/"))
        #expect(excluded.patterns(leavingOutItself: "web/vendor/", roots: ["web/"]) == ["/vendor"])
    }

    @Test("A folder of the tree is marked from the root: /docker at the top, a path deeper")
    func mark() {
        #expect(ExcludedFolders.mark(for: "docker/") == "/docker")
        #expect(ExcludedFolders.mark(for: "docker/mysql/.db-data/") == "docker/mysql/.db-data")
        #expect(ExcludedFolders.kind(of: "/docker") == .rootOnly)
        #expect(ExcludedFolders.kind(of: "node_modules") == .anyDepth)
        #expect(ExcludedFolders.kind(of: "storage/app/") == .path)
        #expect(ExcludedFolders.kind(of: "a/*/b") == nil)
    }

    @Test("Search leaves the folders out with git pathspecs, whatever their case")
    func pathspecs() {
        let excluded = ExcludedFolders(patterns: ["node_modules", "/vendor", "storage/app", "a[1]"])
        #expect(
            excluded.pathspecs == [
                ":(exclude,top,glob,icase)**/node_modules/**", ":(exclude,top,glob,icase)vendor/**",
                ":(exclude,top,glob,icase)storage/app/**", ":(exclude,top,glob,icase)**/a\\[1\\]/**",
            ]
        )
    }

    @Test("Adding refuses patterns, a built-in line, a removed one and one already there")
    func problems() {
        let settings = ExcludedFolderSettings(added: ["/tmp"], removedBuiltIns: ["/vendor"])
        #expect(settings.problem(adding: "storage/app") == nil)
        #expect(settings.problem(adding: "  ") == .empty)
        #expect(settings.problem(adding: "*.log") == .pattern)
        #expect(settings.problem(adding: "../up") == .pattern)
        #expect(settings.problem(adding: "Node_Modules") == .builtIn)
        #expect(settings.problem(adding: "/vendor/") == .removedBuiltIn)
        #expect(settings.problem(adding: "/TMP") == .taken)
        #expect(ExcludedFolderSettings.AddProblem.builtIn.message == "Already built-in")
    }

    @Test("The list and the settings keep through JSON; a missing or broken key reads as none")
    func coding() throws {
        let excluded = ExcludedFolders(patterns: ["node_modules", "storage/app"])
        let decoded = try JSONDecoder().decode(ExcludedFolders.self, from: JSONEncoder().encode(excluded))
        #expect(decoded == excluded)
        #expect(decoded.isExcluded("storage/app/x"))
        let broken = Data(#"{"added": 3, "removedBuiltIns": ["/vendor"]}"#.utf8)
        let settings = try JSONDecoder().decode(ExcludedFolderSettings.self, from: broken)
        #expect(settings == ExcludedFolderSettings(removedBuiltIns: ["/vendor"]))
    }

    @Test("A project's marks keep in its preferences, and an entry with only them is not empty")
    func preferences() throws {
        let entry = ProjectPreferences(
            root: URL(filePath: "/p"),
            excludedFolders: ["/docker"],
            includedFolders: ["/vendor"]
        )
        #expect(!entry.isEmpty)
        let decoded = try JSONDecoder().decode(ProjectPreferences.self, from: JSONEncoder().encode(entry))
        #expect(decoded.excludedFolders == ["/docker"])
        #expect(decoded.includedFolders == ["/vendor"])
        let old = try JSONDecoder().decode(ProjectPreferences.self, from: Data(#"{"root": "file:///p"}"#.utf8))
        #expect(old.excludedFolders.isEmpty && old.includedFolders.isEmpty)
    }
}
