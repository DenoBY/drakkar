import DrakkarModel
import Foundation

extension UnreadableText {
    /// Formats a size as the lists and sentences show it: `3.1 MB`.
    package static func size(_ bytes: Int) -> String {
        // In English whatever the Mac's region, as the words around it are: not `3,1 МБ`.
        Int64(bytes).formatted(.byteCount(style: .file).locale(Locale(identifier: "en_US")))
    }

    /// Returns the sentence shown in place of the text: `dump.sql is too large to show (3.1 MB)`.
    ///
    /// - Parameters:
    ///   - name: The file name.
    ///   - use: What a large file is too large for: `show`, `edit`.
    /// - Returns: The sentence, without a final period.
    package func sentence(name: String, use: String) -> String {
        switch self {
        case .binary: "\(name) is a binary file"
        case .notUTF8: "\(name) is not UTF-8 text"
        case .tooLarge(let bytes): "\(name) is too large to \(use) (\(Self.size(bytes)))"
        }
    }
}
