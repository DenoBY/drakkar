import Foundation

/// The lines git writes into a file it could not merge.
package enum ConflictMarkers {
    /// Returns true when `data` still holds a conflict region: a `<<<<<<<` line and a `>>>>>>>` line after it.
    ///
    /// Both ends are required, so a file that only mentions one marker, such as notes on git, is not taken
    /// for a conflict.
    package static func present(in data: Data) -> Bool {
        // Latin-1 reads any bytes, so a file in another encoding still shows its ASCII markers.
        guard let text = String(bytes: data, encoding: .utf8) ?? String(bytes: data, encoding: .isoLatin1) else {
            return false
        }
        var opened = false
        for line in text.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("<<<<<<<") {
                opened = true
            } else if opened, line.hasPrefix(">>>>>>>") {
                return true
            }
        }
        return false
    }
}
