import Foundation

/// Language servers Drakkar knows out of the box, ported from familiar's `config/lsp.conf`.
package enum BuiltInLanguageServers {
    /// The built-in level of the registry.
    package static let file = LanguageServerConfigFile(servers: servers)

    private static let servers: [String: LanguageServerConfig] = [
        "php": LanguageServerConfig(
            extensions: [".php", ".phtml", ".blade.php"],
            shebangs: ["php"],
            command: ["intelephense", "--stdio"],
            install: .npm("intelephense"),
            roots: ["composer.json"],
            initializationOptions: [
                "storagePath": "${CACHE}",
                "licenceKey": "${env:INTELEPHENSE_LICENCE}",
            ],
            // The tree scan repeats on every start: folders without code are not worth walking.
            settings: [
                "intelephense": [
                    "files": [
                        "exclude": [
                            "**/.git/**", "**/node_modules/**", "**/bower_components/**", "**/.history/**",
                            "**/vendor/**/{Tests,tests}/**", "**/vendor/**/vendor/**", "**/storage/**",
                            "**/bootstrap/cache/**",
                        ]
                    ]
                ]
            ]
        ),
        // MIT and without node, but weaker on framework magic; enable it by disabling `php`.
        "php-phpactor": LanguageServerConfig(
            extensions: [".php", ".phtml", ".blade.php"],
            languageId: "php",
            command: ["phpactor", "language-server"],
            install: .brew("phpactor"),
            roots: ["composer.json"],
            disabled: true
        ),
        "python": LanguageServerConfig(
            extensions: [".py", ".pyi"],
            shebangs: ["python", "python3"],
            command: ["pyright-langserver", "--stdio"],
            install: .brew("pyright"),
            roots: ["pyproject.toml", "setup.py", "setup.cfg", "requirements.txt"]
        ),
        "typescript": LanguageServerConfig(
            extensions: [".ts", ".tsx", ".js", ".jsx", ".mjs", ".cjs"],
            shebangs: ["node"],
            command: ["typescript-language-server", "--stdio"],
            install: .brew("typescript-language-server"),
            roots: ["tsconfig.json", "jsconfig.json", "package.json"]
        ),
        "go": LanguageServerConfig(
            extensions: [".go"],
            command: ["gopls"],
            install: .brew("gopls"),
            roots: ["go.work", "go.mod"],
            shutdownWait: 0.1
        ),
        "rust": LanguageServerConfig(
            extensions: [".rs"],
            command: ["rust-analyzer"],
            install: .brew("rust-analyzer"),
            roots: ["Cargo.toml"]
        ),
        "ruby": LanguageServerConfig(
            extensions: [".rb", ".rake", ".gemspec"],
            shebangs: ["ruby"],
            command: ["ruby-lsp"],
            install: .brew("ruby-lsp"),
            roots: ["Gemfile", ".ruby-version"]
        ),
        "lua": LanguageServerConfig(
            extensions: [".lua"],
            command: ["lua-language-server"],
            install: .brew("lua-language-server"),
            roots: [".luarc.json"]
        ),
        "java": LanguageServerConfig(
            extensions: [".java"],
            command: ["jdtls"],
            install: .brew("jdtls"),
            roots: ["pom.xml", "build.gradle", "build.gradle.kts", "settings.gradle"],
            timeout: 10
        ),
        "c": LanguageServerConfig(
            extensions: [".c", ".h", ".cc", ".cpp", ".hpp", ".cxx", ".m", ".mm"],
            languageId: "cpp",
            command: ["clangd"],
            install: .brew("llvm"),
            roots: ["compile_commands.json", "CMakeLists.txt", "Makefile"]
        ),
        "kotlin": LanguageServerConfig(
            extensions: [".kt", ".kts"],
            command: ["kotlin-language-server"],
            install: .brew("kotlin-language-server"),
            roots: ["build.gradle.kts", "settings.gradle.kts", "pom.xml"]
        ),
        "zig": LanguageServerConfig(
            extensions: [".zig"],
            command: ["zls"],
            install: .brew("zls"),
            roots: ["build.zig"]
        ),
        "bash": LanguageServerConfig(
            extensions: [".sh", ".bash", ".zsh"],
            shebangs: ["bash", "sh", "zsh"],
            languageId: "shellscript",
            command: ["bash-language-server", "start"],
            install: .npm("bash-language-server"),
            roots: [".git"]
        ),
        "swift": LanguageServerConfig(
            extensions: [".swift"],
            command: ["xcrun", "sourcekit-lsp"],
            install: .xcode,
            roots: ["Package.swift"]
        ),
        "elixir": LanguageServerConfig(
            extensions: [".ex", ".exs"],
            command: ["elixir-ls"],
            install: .brew("elixir-ls"),
            roots: ["mix.exs"]
        ),
        "haskell": LanguageServerConfig(
            extensions: [".hs", ".lhs"],
            command: ["haskell-language-server-wrapper", "--lsp"],
            install: .brew("haskell-language-server"),
            roots: ["cabal.project", "stack.yaml", "package.yaml"]
        ),
        "scala": LanguageServerConfig(
            extensions: [".scala", ".sbt", ".sc"],
            command: ["metals"],
            install: .brew("metals"),
            roots: ["build.sbt", "build.sc", "build.mill"]
        ),
        "clojure": LanguageServerConfig(
            extensions: [".clj", ".cljs", ".cljc", ".edn"],
            command: ["clojure-lsp"],
            install: .brew("clojure-lsp"),
            roots: ["deps.edn", "project.clj"]
        ),
        "terraform": LanguageServerConfig(
            extensions: [".tf", ".tfvars"],
            command: ["terraform-ls", "serve"],
            install: .brew("terraform-ls"),
            roots: [".terraform.lock.hcl", "main.tf"]
        ),
        "markdown": LanguageServerConfig(
            extensions: [".md", ".markdown"],
            command: ["marksman", "server"],
            install: .brew("marksman"),
            roots: [".git"]
        ),
        "perl": LanguageServerConfig(
            extensions: [".pl", ".pm", ".t"],
            shebangs: ["perl"],
            command: ["perlnavigator", "--stdio"],
            install: .brew("perlnavigator"),
            roots: ["cpanfile", "Makefile.PL"]
        ),
        "vue": LanguageServerConfig(
            extensions: [".vue"],
            command: ["vue-language-server", "--stdio"],
            install: .npm("@vue/language-server"),
            roots: ["package.json"]
        ),
        "svelte": LanguageServerConfig(
            extensions: [".svelte"],
            command: ["svelteserver", "--stdio"],
            install: .npm("svelte-language-server"),
            roots: ["svelte.config.js", "package.json"]
        ),
        "dockerfile": LanguageServerConfig(
            extensions: ["dockerfile", ".dockerfile"],
            command: ["docker-langserver", "--stdio"],
            install: .npm("dockerfile-language-server-nodejs"),
            roots: [".git"]
        ),
        "yaml": LanguageServerConfig(
            extensions: [".yaml", ".yml"],
            command: ["yaml-language-server", "--stdio"],
            install: .brew("yaml-language-server"),
            roots: [".git"]
        ),
        "json": LanguageServerConfig(
            extensions: [".json", ".jsonc"],
            command: ["vscode-json-language-server", "--stdio"],
            install: .brew("vscode-langservers-extracted"),
            roots: ["package.json", ".git"]
        ),
        "html": LanguageServerConfig(
            extensions: [".html", ".htm"],
            command: ["vscode-html-language-server", "--stdio"],
            install: .brew("vscode-langservers-extracted"),
            roots: ["package.json", ".git"]
        ),
        "css": LanguageServerConfig(
            extensions: [".css", ".scss", ".less"],
            command: ["vscode-css-language-server", "--stdio"],
            install: .brew("vscode-langservers-extracted"),
            roots: ["package.json", ".git"]
        ),
    ]
}
