/// Where a language server for a file is rooted.
package enum ProjectRoot {
    /// Folders that hold installed dependencies rather than projects of the repository.
    ///
    /// Every package in them carries its own marker (`vendor/<org>/<pkg>/composer.json`,
    /// `node_modules/<pkg>/package.json`); rooting a file there would start a separate server
    /// with an unindexed workspace instead of the one that already indexes the dependency.
    package static let dependencyFolders: Set<String> = [
        "vendor", "node_modules", "bower_components", "jspm_packages",
        ".venv", "venv", "site-packages", "dist-packages", "__pypackages__",
        ".build", "Pods", "Carthage", "deps", "_build",
    ]

    /// The project root for a folder.
    ///
    /// The nearest ancestor holding a marker, never above the repository root. A folder inside a
    /// dependency folder belongs to the project that installed it, so the climb starts above the
    /// outermost dependency folder.
    ///
    /// - Parameters:
    ///   - directory: Standardized absolute folder of the file.
    ///   - repositoryRoot: Standardized absolute repository root; also the answer when nothing is found
    ///     or the folder lies outside it.
    ///   - hasMarker: Whether a folder holds one of the server's root markers.
    /// - Returns: The absolute project root.
    package static func resolve(
        directory: String,
        repositoryRoot: String,
        hasMarker: (String) -> Bool
    ) -> String {
        let stop = repositoryRoot
        let prefix = stop.hasSuffix("/") ? stop : stop + "/"
        // A jump to a definition can lead outside the repository (stdlib, a global package cache);
        // climbing from there would find a marker in a foreign tree and start a needless server.
        guard directory == stop || directory.hasPrefix(prefix) else { return repositoryRoot }
        var current = directory
        if directory != stop {
            let components = directory.dropFirst(prefix.count).split(separator: "/")
            if let outermost = components.firstIndex(where: { dependencyFolders.contains(String($0)) }) {
                let owner = components[..<outermost].joined(separator: "/")
                current = owner.isEmpty ? stop : prefix + owner
            }
        }
        while true {
            if hasMarker(current) { return current }
            let parent = Self.parent(of: current)
            if current == stop || parent == current { return repositoryRoot }
            current = parent
        }
    }

    /// The folder above an absolute path, as `NSString.deletingLastPathComponent` gives it: `/` above `/a` and above
    /// itself, a trailing slash ignored.
    package static func parent(of path: String) -> String {
        var path = Substring(path)
        while path.count > 1, path.hasSuffix("/") { path = path.dropLast() }
        guard let slash = path.lastIndex(of: "/") else { return String(path) }
        return slash == path.startIndex ? "/" : String(path[..<slash])
    }
}
