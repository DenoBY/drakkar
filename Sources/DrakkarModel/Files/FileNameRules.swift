#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Why a typed file name cannot be used, in words a view can set with names in another font.
package struct FileNameProblem: Sendable, Hashable {
    /// One stretch of the sentence.
    package enum Part: Sendable, Hashable {
        case words(String)
        /// A file name, a folder or a path character the user typed or sees in the tree.
        case name(String)
    }

    package var parts: [Part]

    package init(parts: [Part]) {
        self.parts = parts
    }

    /// The sentence as plain text.
    package var text: String {
        parts.map { part in
            switch part {
            case .words(let words): words
            case .name(let name): name
            }
        }
        .joined()
    }

    fileprivate static func taken(_ name: String, in folder: String?) -> FileNameProblem {
        let place: [Part] = folder.map { [.words(" already exists in "), .name($0)] } ?? [.words(" already exists")]
        return FileNameProblem(parts: [.name(name)] + place)
    }
}

/// What a typed file name allows.
package enum FileNameCheck: Sendable, Hashable {
    /// Nothing to apply yet, with nothing to say about it: empty, unchanged or still being typed.
    case incomplete
    case problem(FileNameProblem)
    case valid

    /// What to say under the field, if anything.
    package var problem: FileNameProblem? {
        if case .problem(let problem) = self { problem } else { nil }
    }

    /// Whether the action can go ahead.
    package var isValid: Bool { self == .valid }
}

/// What Rename… and New file… accept, checked while the user types.
///
/// Names are compared without regard to case, as the Mac's disk does. Spaces around the typed text
/// do not count, as the file operations drop them.
package enum FileNameRules {
    /// Checks the new name of a file or folder.
    ///
    /// - Parameters:
    ///   - name: The text typed.
    ///   - current: The name it has; the same name in another case is a rename like any other.
    ///   - siblings: Names of what is in its folder, itself included or not.
    ///   - folder: How to call the folder, `nil` for the root of the project.
    /// - Returns: Whether the name can be applied, and what to say when it cannot.
    package static func rename(
        _ name: String,
        current: String,
        siblings: Set<String>,
        folder: String?
    ) -> FileNameCheck {
        let name = name.trimming(.whitespaces)
        guard !name.isEmpty, name != current else { return .incomplete }
        if name.contains("/") {
            return .problem(FileNameProblem(parts: [.words("A name cannot contain "), .name("/")]))
        }
        if name == "." || name == ".." {
            return .problem(FileNameProblem(parts: [.name(name), .words(" cannot be a name")]))
        }
        guard folded(siblings.subtracting([current])).contains(name.lowercased()) else { return .valid }
        return .problem(.taken(name, in: folder))
    }

    /// Checks the name, or the path through folders to make, of a new file.
    ///
    /// A first segment that names a folder of `folders` is fine with more segments after it: the
    /// file goes inside. What is deeper in the path is found out when the file is created.
    ///
    /// - Parameters:
    ///   - path: The text typed, relative to `folder`.
    ///   - siblings: Names of what is in the folder.
    ///   - folders: Those of `siblings` that are folders.
    ///   - folder: How to call the folder, `nil` for the root of the project.
    /// - Returns: Whether the path can be applied, and what to say when it cannot.
    package static func newFile(
        _ path: String,
        siblings: Set<String>,
        folders: Set<String> = [],
        folder: String?
    ) -> FileNameCheck {
        let path = path.trimming(.whitespaces)
        guard !path.isEmpty else { return .incomplete }
        if path.hasPrefix("/") {
            return .problem(FileNameProblem(parts: [.words("A path cannot start with "), .name("/")]))
        }
        let segments = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        if segments.contains("..") {
            return .problem(FileNameProblem(parts: [.words("A path cannot contain "), .name("..")]))
        }
        // `a/` and `.` come on the way to `a/b.py` and `.env`: too early to call them wrong.
        guard !path.hasSuffix("/"), let first = segments.first, segments.last != "." else { return .incomplete }
        let isInsideFolder = segments.count > 1 && folded(folders).contains(first.lowercased())
        guard !isInsideFolder, folded(siblings).contains(first.lowercased()) else { return .valid }
        return .problem(.taken(first, in: folder))
    }

    private static func folded(_ names: Set<String>) -> Set<String> {
        Set(names.map { $0.lowercased() })
    }
}
