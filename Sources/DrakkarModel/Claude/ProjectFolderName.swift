#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Names of project folders in `~/.claude/projects`.
package enum ProjectFolderName {
    /// Longest name Claude Code keeps as is; longer ones are cut and get a hash suffix.
    package static let maxLength = 200

    /// The folder name Claude Code uses for a project path.
    ///
    /// Every UTF-16 unit that is not an ASCII letter or digit becomes `-`, as the JavaScript
    /// `replace(/[^a-zA-Z0-9]/g, "-")` in Claude Code does: `/Users/me/apex_lap` becomes
    /// `-Users-me-apex-lap`, and a character outside the BMP becomes `--`. A name longer than 200
    /// is cut to 200 and followed by `-` and the base-36 Java-style string hash of the path.
    /// Checked against the Claude Code 2.1 binary; the format is not documented.
    package static func encode(_ path: String) -> String {
        let dash = UInt16(UInt8(ascii: "-"))
        let units = path.utf16.map { isASCIIAlphanumeric($0) ? $0 : dash }
        let name = String(decoding: units, as: UTF16.self)
        guard units.count > maxLength else { return name }
        let cut = String(decoding: units.prefix(maxLength), as: UTF16.self)
        return "\(cut)-\(String(abs(Int64(hash(path))), radix: 36))"
    }

    /// The folder name of a workspace's sessions on a server, whose agents run with
    /// `CLAUDE_CODE_PROJECT_DIR_NAME` set to it: the workspace's marker id, so its sessions do not follow its path.
    package static func workspace(_ id: UUID) -> String {
        id.uuidString.lowercased()
    }

    private static func isASCIIAlphanumeric(_ unit: UInt16) -> Bool {
        switch unit {
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A: true
        default: false
        }
    }

    /// The 32-bit string hash `h = h * 31 + unit` over UTF-16 units, with overflow wrapping.
    static func hash(_ text: String) -> Int32 {
        text.utf16.reduce(Int32(0)) { ($0 &<< 5) &- $0 &+ Int32($1) }
    }
}
