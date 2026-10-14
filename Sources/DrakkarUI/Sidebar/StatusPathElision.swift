import Foundation

/// Cuts a path in the middle so its file name always shows: `app/Domains/…/ChargesAiTokens.php`.
enum StatusPathElision {
    /// The longest form of `path` that `measure` puts within `width`: the whole path, then fewer leading
    /// folders before `…/`, then the bare file name when nothing else fits.
    static func fit(_ path: String, width: CGFloat, measure: (String) -> CGFloat) -> String {
        guard measure(path) > width else { return path }
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count > 2, let name = parts.last else { return parts.last ?? path }
        for kept in stride(from: parts.count - 2, through: 1, by: -1) {
            let form = (Array(parts.prefix(kept)) + ["…", name]).joined(separator: "/")
            if measure(form) <= width { return form }
        }
        return name
    }
}
