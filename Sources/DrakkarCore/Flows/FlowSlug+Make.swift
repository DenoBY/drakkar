import DrakkarModel
import Foundation

extension FlowSlug {
    /// Makes a slug from `title` that is not in `taken`.
    ///
    /// Letters are transliterated to Latin and lowercased, anything else becomes `-`; a reserved
    /// prefix is dropped; a taken slug gets `-2`, `-3` and so on.
    ///
    /// - Parameters:
    ///   - title: The name the user typed.
    ///   - taken: Slugs already used in the same folder.
    ///   - fallback: The slug used when the title has no usable letters; must be valid.
    ///   - reserved: The words no name may be or start with as `<word>-`.
    /// - Returns: A valid slug not in `taken`.
    package static func make(
        from title: String,
        taken: Set<String> = [],
        fallback: String = "line",
        reserved: [String]
    ) -> String {
        make(fromFolded: folded(title), taken: taken, fallback: fallback, reserved: reserved)
    }

    /// `title` transliterated to Latin, lowercased and without diacritics, as ``make(from:taken:fallback:reserved:)``
    /// reads it.
    package static func folded(_ title: String) -> String {
        let latin = title.applyingTransform(.toLatin, reverse: false) ?? title
        return latin.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
    }
}
