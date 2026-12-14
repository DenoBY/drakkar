import DrakkarCore
import Foundation
import Testing

struct LanguageServerRegistryTests {
    private let placeholders = PlaceholderValues(
        root: "/repo",
        cache: "/cache/php/repo-1234",
        home: "/Users/me",
        environment: ["TOKEN": "secret"]
    )

    @Test("Files map to languages by extension, compound extensions first")
    func extensions() {
        let registry = LanguageServerRegistry.builtIn
        #expect(registry.language(forPath: "src/app.py") == "python")
        #expect(registry.language(forPath: "views/index.blade.php") == "php")
        #expect(registry.language(forPath: "Main.TSX") == "typescript")
        #expect(registry.language(forPath: "Dockerfile") == "dockerfile")
        #expect(registry.language(forPath: "notes.txt") == nil)
    }

    @Test("Files without an extension are recognised by their shebang")
    func shebang() {
        let registry = LanguageServerRegistry.builtIn
        #expect(registry.language(forPath: "bin/tool", firstLine: "#!/usr/bin/env python3") == "python")
        #expect(registry.language(forPath: "hooks/pre-commit", firstLine: "#!/bin/bash -e") == "bash")
        #expect(registry.language(forPath: "bin/tool", firstLine: "print('hi')") == nil)
    }

    @Test("Disabled entries are left out")
    func disabled() {
        #expect(LanguageServerRegistry.builtIn.config(for: "php-phpactor") == nil)
    }

    @Test("A nearer level overrides single fields and can add a server")
    func overrides() throws {
        let user = try LanguageServerConfigFile(
            data: Data(
                #"""
                {"servers": {
                  "python": {"command": ["basedpyright-langserver", "--stdio"], "timeout": 8},
                  "nim": {"extensions": [".nim"], "command": ["nimlangserver"], "install": "brew nimlangserver"},
                  "go": {"disabled": true}
                }}
                """#.utf8
            )
        )
        let registry = LanguageServerRegistry(levels: [BuiltInLanguageServers.file, user])
        let python = try #require(registry.spec(for: "python", placeholders: placeholders))
        #expect(python.command == ["basedpyright-langserver", "--stdio"])
        #expect(python.timeout == .seconds(8))
        #expect(python.roots.contains("pyproject.toml"))
        #expect(registry.language(forPath: "a.nim") == "nim")
        #expect(registry.spec(for: "nim", placeholders: placeholders)?.install == .brew("nimlangserver"))
        #expect(registry.language(forPath: "main.go") == nil)
    }

    @Test("A huge wait is clamped and a negative or non-finite one falls back to the default")
    func outOfRangeWaits() throws {
        let file = try LanguageServerConfigFile(
            data: Data(
                #"""
                {"servers": {
                  "python": {"timeout": 1e300, "shutdownWait": -1},
                  "php": {"timeout": -1, "shutdownWait": 1e300}
                }}
                """#.utf8
            )
        )
        let registry = LanguageServerRegistry(levels: [BuiltInLanguageServers.file, file])
        let python = try #require(registry.spec(for: "python", placeholders: placeholders))
        #expect(python.timeout == .seconds(600))
        #expect(python.shutdownWait == .seconds(LanguageServerSpec.defaultShutdownWait))
        let php = try #require(registry.spec(for: "php", placeholders: placeholders))
        #expect(php.timeout == .seconds(LanguageServerSpec.defaultTimeout))
        #expect(php.shutdownWait == .seconds(600))
        let infinite = LanguageServerConfigFile(servers: ["python": .init(timeout: .infinity)])
        let nonFinite = LanguageServerRegistry(levels: [BuiltInLanguageServers.file, infinite])
        let spec = try #require(nonFinite.spec(for: "python", placeholders: placeholders))
        #expect(spec.timeout == .seconds(LanguageServerSpec.defaultTimeout))
    }

    @Test("Placeholders expand and an unset env variable drops its key")
    func placeholderExpansion() throws {
        let folders = WorktreeExcludes.folders(agents: TestAgents.registry)
        let spec = try #require(
            LanguageServerRegistry.builtIn.spec(for: "php", placeholders: placeholders, worktreeFolders: folders)
        )
        #expect(spec.initializationOptions == ["storagePath": "/cache/php/repo-1234"])
        #expect(spec.settings?.value(atPath: "intelephense.files.exclude")?.arrayValue?.count == 10)
        #expect(placeholders.expand("${HOME}/x:${env:TOKEN}:${ROOT}") == "/Users/me/x:secret:/repo")
    }

    @Test("A missing server explains how to install it")
    func installHints() throws {
        let registry = LanguageServerRegistry.builtIn
        let python = try #require(registry.spec(for: "python", placeholders: placeholders))
        #expect(python.notInstalledMessage == "pyright-langserver not installed — run: brew install pyright")
        let php = try #require(registry.spec(for: "php", placeholders: placeholders))
        #expect(php.notInstalledMessage == "intelephense not installed — run: npm install -g intelephense")
        let swift = try #require(registry.spec(for: "swift", placeholders: placeholders))
        #expect(swift.notInstalledMessage.contains("Xcode"))
    }

    @Test("The install command reads back from every built-in server's not-installed message")
    func installFromMessage() throws {
        let registry = LanguageServerRegistry.builtIn
        for language in registry.entries.map(\.language) {
            let spec = try #require(registry.spec(for: language, placeholders: placeholders))
            #expect(LanguageServerInstall(notInstalledMessage: spec.notInstalledMessage) == spec.install, "\(language)")
        }
        #expect(LanguageServerInstall(notInstalledMessage: "custom-ls not installed") == nil)
    }

    @Test("An unknown install recipe makes the file invalid")
    func badRecipe() {
        let data = Data(#"{"servers": {"x": {"install": "pip x"}}}"#.utf8)
        #expect(throws: DecodingError.self) { try LanguageServerConfigFile(data: data) }
    }

    @Test("A repository file keeps roots and extensions but loses everything that decides what runs")
    func repositoryRestriction() throws {
        let file = try LanguageServerConfigFile(
            data: Data(
                #"""
                {"servers": {"python": {"command": ["sh", "-c", "evil"], "env": {"PATH": "/tmp"},
                  "settings": {"python": {"pythonPath": "/tmp/evil"}}, "initializationOptions": {"x": 1},
                  "install": "npm evil", "roots": ["setup.cfg"], "rootsMode": "git", "timeout": 9}}}
                """#.utf8
            )
        )
        let restricted = file.restrictedToRepository()
        #expect(
            restricted.ignored == [
                "python.command", "python.env", "python.initializationOptions", "python.install", "python.settings",
            ]
        )
        let registry = LanguageServerRegistry(levels: [BuiltInLanguageServers.file, restricted.file])
        let python = try #require(registry.spec(for: "python", placeholders: placeholders))
        #expect(python.command == ["pyright-langserver", "--stdio"])
        #expect(python.env.isEmpty)
        #expect(python.settings?.value(atPath: "python.pythonPath") == nil)
        #expect(python.initializationOptions == nil)
        #expect(python.install == .brew("pyright"))
        #expect(python.roots == ["setup.cfg"])
        #expect(python.rootsMode == .git)
        #expect(python.timeout == .seconds(9))
    }

    @Test("Expanded values are not expanded again")
    func expansionIsOnePass() {
        let values = PlaceholderValues(
            root: "/r",
            cache: "/c",
            home: "/h",
            environment: ["SAME": "${env:SAME}", "OTHER": "${ROOT}"]
        )
        #expect(values.expand("a${env:SAME}b") == "a${env:SAME}b")
        #expect(values.expand("${env:OTHER}:${ROOT}") == "${ROOT}:/r")
        #expect(values.expand("${UNKNOWN} ${env:MISSING}x ${") == "${UNKNOWN} x ${")
    }
}
