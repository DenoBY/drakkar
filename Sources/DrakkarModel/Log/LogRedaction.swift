/// What a log file keeps of a line's `detail`: short, with the home folder as `~` and secrets masked.
///
/// The callers keep the environment, prompts and terminal text out of `detail` in the first place; this is the net
/// under them, for what a program's stderr or an error's text may carry.
package enum LogRedaction {
    /// The most bytes of `detail` a log file keeps.
    package static let detailLimit = 512
    /// What stands for a masked secret.
    static let mask = "<redacted>"
    /// Words after which a value is a secret: `token=…`, `Authorization: Bearer …`, `"password": "…"`.
    static let secretKeys = [
        "token", "secret", "password", "passwd", "apikey", "api_key", "api-key", "authorization", "bearer", "cookie",
        "credential", "private_key", "private-key",
    ]

    /// `detail` as a log file keeps it.
    ///
    /// - Parameters:
    ///   - detail: The line's detail.
    ///   - home: The user's home folder, written as `~`; `nil` or `/` to keep paths as they are.
    /// - Returns: At most ``detailLimit`` bytes, a cut one ending in `…`.
    package static func redacted(_ detail: String, home: String?) -> String {
        var text = detail
        if let home, home.count > 1 {
            let trimmed = home.hasSuffix("/") ? String(home.dropLast()) : home
            text = text.replacing(trimmed, with: "~")
        }
        return cut(masked(text))
    }

    /// `text` with the value after each of ``secretKeys`` replaced by ``mask``.
    static func masked(_ text: String) -> String {
        let scalars = Array(text.unicodeScalars)
        let lowered = scalars.map(lowerASCII)
        var output = String.UnicodeScalarView()
        var index = 0
        while index < scalars.count {
            guard let key = secretKeys.first(where: { matches($0, in: lowered, at: index) }) else {
                output.append(scalars[index])
                index += 1
                continue
            }
            let keyEnd = index + key.unicodeScalars.count
            output.append(contentsOf: scalars[index..<keyEnd])
            index = keyEnd
            // `"token": "abc"`, `token=abc`, `Bearer abc`, `Authorization: Bearer abc`: the separators, then the value.
            var cursor = index
            var assigns = key == "bearer"
            while cursor < scalars.count, separators.contains(scalars[cursor]) {
                assigns = assigns || scalars[cursor] == "=" || scalars[cursor] == ":"
                cursor += 1
            }
            // The word in its own right, such as "token expired", has no value after it.
            guard assigns, cursor > index, cursor < scalars.count, !ends.contains(scalars[cursor]) else { continue }
            let quote = quotes.contains(scalars[cursor - 1]) ? scalars[cursor - 1] : nil
            // `Authorization: Bearer abc` masks abc, not Bearer.
            if let scheme = ["bearer ", "basic ", "token "].first(where: { matches($0, in: lowered, at: cursor) }) {
                cursor += scheme.unicodeScalars.count
            }
            output.append(contentsOf: scalars[index..<cursor])
            output.append(contentsOf: mask.unicodeScalars)
            if let quote {
                while cursor < scalars.count, scalars[cursor] != quote, scalars[cursor] != "\n" {
                    cursor += scalars[cursor] == "\\" ? 2 : 1
                }
                cursor = min(cursor, scalars.count)
            } else {
                while cursor < scalars.count, !ends.contains(scalars[cursor]) { cursor += 1 }
            }
            index = cursor
        }
        return String(output)
    }

    /// `text` cut to ``detailLimit`` bytes at a whole character.
    static func cut(_ text: String) -> String {
        guard text.utf8.count > detailLimit else { return text }
        var kept = ""
        var bytes = 0
        let room = detailLimit - "…".utf8.count
        for character in text {
            let size = character.utf8.count
            guard bytes + size <= room else { break }
            kept.append(character)
            bytes += size
        }
        return kept + "…"
    }

    /// What may come between a secret's key and its value.
    private static let separators: Set<Unicode.Scalar> = ["=", ":", " ", "\"", "'"]
    private static let quotes: Set<Unicode.Scalar> = ["\"", "'"]
    /// What ends a value.
    private static let ends: Set<Unicode.Scalar> = [" ", "\n", "\t", "\"", "'", ",", "&", ";", "}", ")", "]"]

    private static func matches(_ word: String, in scalars: [Unicode.Scalar], at index: Int) -> Bool {
        let wanted = Array(word.unicodeScalars)
        guard index + wanted.count <= scalars.count else { return false }
        // A key starts a word: `mytoken=` is not `token=`, `x-drakkar-token:` and `GITHUB_TOKEN=` are.
        if index > 0, scalars[index - 1].properties.isAlphabetic || ("0"..."9").contains(scalars[index - 1]) {
            return false
        }
        return scalars[index..<index + wanted.count].elementsEqual(wanted)
    }

    private static func lowerASCII(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
        ("A"..."Z").contains(scalar) ? Unicode.Scalar(scalar.value + 32) ?? scalar : scalar
    }
}
