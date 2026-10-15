import DrakkarCore
import Foundation
import Testing

struct WorktreeExcludesTests {
    private let placeholders = PlaceholderValues(root: "/repo", cache: "/c", home: "/h", environment: [:])

    private func spec(_ language: String, _ config: LanguageServerConfig) throws -> LanguageServerSpec {
        let registry = LanguageServerRegistry(levels: [LanguageServerConfigFile(servers: [language: config])])
        return try #require(registry.spec(for: language, placeholders: placeholders))
    }

    @Test("Each server with an exclude setting gets the folders in its own place")
    func payloads() throws {
        let registry = LanguageServerRegistry.builtIn
        let php = try #require(registry.spec(for: "php", placeholders: placeholders))
        let globs = try #require(php.settings?.value(atPath: "intelephense.files.exclude")?.arrayValue)
        #expect(globs.contains("**/.claude/worktrees/**") && globs.contains("**/.worktrees/**"))
        #expect(globs.contains("**/node_modules/**"))

        let python = try #require(registry.spec(for: "python", placeholders: placeholders))
        let exclude = python.settings?.value(atPath: "python.analysis.exclude")?.arrayValue
        #expect(exclude?.contains("**/.claude/worktrees") == true && exclude?.contains("**/__pycache__") == true)

        let go = try #require(registry.spec(for: "go", placeholders: placeholders))
        #expect(go.initializationOptions?["directoryFilters"]?.arrayValue?.contains("-.claude/worktrees") == true)

        let rust = try #require(registry.spec(for: "rust", placeholders: placeholders))
        #expect(
            rust.initializationOptions?.value(atPath: "files.excludeDirs")?.arrayValue
                == [".claude/worktrees", ".worktrees"]
        )

        let typescript = try #require(registry.spec(for: "typescript", placeholders: placeholders))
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
}
