import Foundation

/// The kind of a file as its icon shows it in every list of files.
///
/// There are 34 types; any other file has no type and keeps the plain file outline.
package enum FileType: String, Sendable, CaseIterable {
    case php, blade, phpunit, javascript, typescript, react, vue, html, css, sass, json, npm
    case markdown, readme, yaml, xml, toml, env, shell, database, lock, image, svg, docker, git
    case python, go, rust, swift, text, log, test, table, video

    /// Finds the type of a file by its name: the whole name first, then the longest extension.
    ///
    /// Whole names win over extensions so that `package.json`, `pnpm-lock.yaml` or `README.md` get
    /// their own icon; among extensions `.blade.php` wins over `.php` and `.test.ts` over `.ts`.
    /// - Parameter fileName: A file name or a path; only the last component counts, case ignored.
    /// - Returns: The type, or `nil` for a file v1 has no icon for.
    package static func of(_ fileName: String) -> FileType? {
        let name = (fileName as NSString).lastPathComponent.lowercased()
        if let type = byName[name] { return type }
        if name == ".env" || name.hasPrefix(".env.") { return .env }
        if name.hasPrefix("dockerfile.") { return .docker }
        if name.split(separator: ".").first == "readme" { return .readme }
        // Every suffix after a dot, longest first: `a.test.ts` tries `test.ts`, then `ts`.
        // A leading dot (`.zshrc`) starts a name, not an extension.
        var rest = name.drop { $0 == "." }
        while let dot = rest.firstIndex(of: ".") {
            rest = rest[rest.index(after: dot)...]
            if let type = byExtension[String(rest)] { return type }
        }
        return nil
    }

    private static let byName: [String: FileType] = [
        "artisan": .blade,
        "phpunit.xml": .phpunit, "phpunit.xml.dist": .phpunit,
        "composer.json": .json, "composer.lock": .json,
        "package.json": .npm, "package-lock.json": .npm,
        "pnpm-lock.yaml": .lock, "bun.lockb": .lock,
        "dockerfile": .docker, "containerfile": .docker, ".dockerignore": .docker,
        "compose.yml": .docker, "compose.yaml": .docker,
        "docker-compose.yml": .docker, "docker-compose.yaml": .docker,
        ".gitignore": .git, ".gitattributes": .git, ".gitmodules": .git, ".gitkeep": .git,
    ]

    private static let byExtension: [String: FileType] = {
        let groups: [FileType: [String]] = [
            .php: ["php"],
            .blade: ["blade.php"],
            .javascript: ["js", "mjs", "cjs"],
            .typescript: ["ts", "mts", "cts"],
            .react: ["jsx", "tsx"],
            .vue: ["vue"],
            .html: ["html", "htm"],
            .css: ["css"],
            .sass: ["scss", "sass"],
            .json: ["json", "jsonc"],
            .markdown: ["md", "markdown"],
            .yaml: ["yml", "yaml"],
            .xml: ["xml"],
            .toml: ["toml"],
            .env: ["env"],
            .shell: ["sh", "bash", "zsh"],
            .database: ["sql", "sqlite", "sqlite3"],
            .lock: ["lock"],
            .image: ["png", "jpg", "jpeg", "gif", "webp", "bmp", "tif", "tiff", "heic", "ico", "icns"],
            .svg: ["svg"],
            .docker: ["dockerfile"],
            .python: ["py"],
            .go: ["go"],
            .rust: ["rs"],
            .swift: ["swift"],
            .text: ["txt"],
            .log: ["log"],
            .table: ["csv", "tsv", "xlsx", "xlsm", "xltx"],
            .video: ["mp4", "mov", "m4v", "webm", "mkv", "avi"],
            .test: ["js", "ts", "jsx", "tsx", "mjs"].flatMap { ["test." + $0, "spec." + $0] },
        ]
        return Dictionary(uniqueKeysWithValues: groups.flatMap { type, suffixes in suffixes.map { ($0, type) } })
    }()
}
