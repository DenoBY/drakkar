import DrakkarCore
import Foundation
import Testing

struct WorktreeExcludesTests {
    private let placeholders = PlaceholderValues(root: "/repo", cache: "/c", home: "/h", environment: [:])
    private let folders = WorktreeExcludes.folders(agents: TestAgents.registry)

    private func spec(_ language: String, _ config: LanguageServerConfig) throws -> LanguageServerSpec {
        let registry = LanguageServerRegistry(levels: [LanguageServerConfigFile(servers: [language: config])])
        return try #require(registry.spec(for: language, placeholders: placeholders, worktreeFolders: folders))
    }

    @Test("Each server with an exclude setting gets the folders in its own place")
    func payloads() throws {
        let registry = LanguageServerRegistry.builtIn
        let php = try #require(registry.spec(for: "php", placeholders: placeholders, worktreeFolders: folders))
        let globs = try #require(php.settings?.value(atPath: "intelephense.files.exclude")?.arrayValue)
        #expect(globs.contains("**/.claude/worktrees/**") && globs.contains("**/.worktrees/**"))
        #expect(globs.contains("**/node_modules/**"))

        // pyright's own default `**/.*` skips both folders; any list would replace it and turn off
        // pyright's virtualenv skipping.
        let python = try #require(registry.spec(for: "python", placeholders: placeholders, worktreeFolders: folders))
        #expect(python.settings?.value(atPath: "python.analysis.exclude") == nil)

        let go = try #require(registry.spec(for: "go", placeholders: placeholders, worktreeFolders: folders))
        #expect(
            go.initializationOptions?["directoryFilters"]?.arrayValue
                == ["-**/node_modules", "-.claude/worktrees", "-.worktrees"]
        )

        let rust = try #require(registry.spec(for: "rust", placeholders: placeholders, worktreeFolders: folders))
        #expect(
            rust.initializationOptions?.value(atPath: "files.excludeDirs")?.arrayValue
                == [".claude/worktrees", ".worktrees"]
        )

        let typescript = try #require(
            registry.spec(for: "typescript", placeholders: placeholders, worktreeFolders: folders)
        )
        #expect(typescript.settings == nil && typescript.initializationOptions == nil)
    }

    @Test("A user's settings are kept and the exclude is added to them")
    func mergesUserConfig() throws {
        let user = LanguageServerConfig(
            command: ["basedpyright-langserver", "--stdio"],
            settings: ["python": ["analysis": ["exclude": ["**/build"], "typeCheckingMode": "strict"]]]
        )
        let settings = try #require(spec("python", user).settings)
        let exclude = try #require(settings.value(atPath: "python.analysis.exclude")?.arrayValue)
        #expect(exclude.first == "**/build" && exclude.contains("**/.claude/worktrees"))
        #expect(settings.value(atPath: "python.analysis.typeCheckingMode") == "strict")

        let go = try spec(
            "go",
            LanguageServerConfig(command: ["/opt/bin/gopls"], initializationOptions: ["staticcheck": true])
        )
        #expect(go.initializationOptions?["staticcheck"] == true)
        #expect(go.initializationOptions?["directoryFilters"] != nil)
    }

    @Test("intelephense settings of the user's own keep intelephense's default excludes beside the folders")
    func intelephenseDefaultsKept() throws {
        let user = LanguageServerConfigFile(
            servers: ["php": LanguageServerConfig(settings: ["intelephense": ["environment": ["phpVersion": "8.2"]]])]
        )
        let registry = LanguageServerRegistry(levels: [BuiltInLanguageServers.file, user])
        let settings = try #require(
            registry.spec(for: "php", placeholders: placeholders, worktreeFolders: folders)?.settings
        )
        #expect(settings.value(atPath: "intelephense.environment.phpVersion") == "8.2")
        let globs = try #require(settings.value(atPath: "intelephense.files.exclude")?.arrayValue)
        #expect(globs.starts(with: WorktreeExcludes.intelephenseDefaults))
        #expect(globs.contains("**/node_modules/**") && globs.contains("**/.git/**"))
        #expect(globs.suffix(2) == ["**/.claude/worktrees/**", "**/.worktrees/**"])

        let own = try spec(
            "php",
            LanguageServerConfig(
                command: ["/opt/homebrew/bin/intelephense", "--stdio"],
                settings: ["intelephense": ["files": ["exclude": ["**/cache/**"]]]]
            )
        )
        #expect(
            own.settings?.value(atPath: "intelephense.files.exclude")?.arrayValue
                == ["**/cache/**", "**/.claude/worktrees/**", "**/.worktrees/**"]
        )
    }

    @Test("pyright's own exclude list gains only the folders; without one it gets none")
    func pyrightKeepsUserIntent() throws {
        let own = try spec(
            "python",
            LanguageServerConfig(
                command: ["pyright-langserver", "--stdio"],
                settings: ["python": ["analysis": ["exclude": ["**/build"]]]]
            )
        )
        #expect(
            own.settings?.value(atPath: "python.analysis.exclude")?.arrayValue
                == ["**/build", "**/.claude/worktrees", "**/.worktrees"]
        )

        let none = try spec(
            "python",
            LanguageServerConfig(
                command: ["pyright-langserver", "--stdio"],
                settings: ["python": ["analysis": ["typeCheckingMode": "strict"]]]
            )
        )
        #expect(none.settings == ["python": ["analysis": ["typeCheckingMode": "strict"]]])
    }

    @Test("basedpyright gets the folders in the section it reads: basedpyright.analysis when the user has it")
    func basedpyrightSection() throws {
        let based = try spec(
            "python",
            LanguageServerConfig(
                command: ["basedpyright-langserver", "--stdio"],
                settings: ["basedpyright": ["analysis": ["typeCheckingMode": "standard"]]]
            )
        )
        let settings = try #require(based.settings)
        #expect(settings.value(atPath: "basedpyright.analysis.typeCheckingMode") == "standard")
        #expect(
            settings.value(atPath: "basedpyright.analysis.exclude")?.arrayValue
                == ["**/.claude/worktrees", "**/.worktrees"]
        )
        #expect(settings["python"] == nil)

        let plain = try spec("python", LanguageServerConfig(command: ["basedpyright-langserver", "--stdio"]))
        #expect(
            plain.settings?.value(atPath: "python.analysis.exclude")?.arrayValue
                == ["**/.claude/worktrees", "**/.worktrees"]
        )
    }

    @Test("gopls and rust-analyzer lists of the user's own keep their items and gain only the folders")
    func userListsKept() throws {
        let go = try spec(
            "go",
            LanguageServerConfig(command: ["gopls"], initializationOptions: ["directoryFilters": ["-vendor"]])
        )
        #expect(
            go.initializationOptions?["directoryFilters"]?.arrayValue == [
                "-vendor", "-.claude/worktrees", "-.worktrees",
            ]
        )

        let rust = try spec(
            "rust",
            LanguageServerConfig(
                command: ["/opt/homebrew/bin/rust-analyzer"],
                initializationOptions: ["files": ["excludeDirs": ["target", ".worktrees"], "watcher": "client"]]
            )
        )
        #expect(rust.initializationOptions?.value(atPath: "files.watcher") == "client")
        #expect(
            rust.initializationOptions?.value(atPath: "files.excludeDirs")?.arrayValue
                == ["target", ".worktrees", ".claude/worktrees"]
        )
        #expect(rust.settings == nil)

        // Settings make rust-analyzer pull its section, which replaces the initialization options.
        let pulled = try spec(
            "rust",
            LanguageServerConfig(
                command: ["rust-analyzer"],
                settings: ["rust-analyzer": ["cargo": ["features": "all"]]]
            )
        )
        #expect(pulled.settings?.value(atPath: "rust-analyzer.cargo.features") == "all")
        #expect(
            pulled.settings?.value(atPath: "rust-analyzer.files.excludeDirs")?.arrayValue
                == [".claude/worktrees", ".worktrees"]
        )
        #expect(
            pulled.initializationOptions?.value(atPath: "files.excludeDirs")?.arrayValue
                == [".claude/worktrees", ".worktrees"]
        )
    }
}
