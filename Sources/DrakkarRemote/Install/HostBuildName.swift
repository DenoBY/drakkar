import Foundation

/// A build as the name of its folder on a server, `~/.drakkar-host/bin/<build>/`: letters, digits and
/// `. _ + -`, not starting with a dot and without `..`, as `Scripts/build_host.sh` allows.
package enum HostBuildName {
    /// Whether `build` can name a folder on the server and go into a shell line unquoted.
    package static func isValid(_ build: String) -> Bool {
        let allowed = build.unicodeScalars.allSatisfy {
            $0.isASCII && ($0.properties.isAlphabetic || "0123456789.-_+".unicodeScalars.contains($0))
        }
        return !build.isEmpty && allowed && !build.hasPrefix(".") && !build.contains("..")
    }

    /// The build of this Mac's app as its hosts' folder name: the version, then `+` and the seconds of its
    /// executable's date, which a local build changes while the version stays.
    ///
    /// - Parameters:
    ///   - version: The app's version, such as `0.1.0`; a character a folder name cannot hold becomes `-`.
    ///   - executableDate: When the app's executable was written; `nil` when it does not read.
    /// - Returns: The build, valid by ``isValid(_:)``.
    package static func mac(version: String, executableDate: Date?) -> String {
        var name = String(
            String.UnicodeScalarView(
                version.unicodeScalars.map { scalar in
                    scalar.isASCII
                        && (scalar.properties.isAlphabetic || "0123456789._-".unicodeScalars.contains(scalar))
                        ? scalar : "-"
                }
            )
        )
        while name.hasPrefix(".") { name.removeFirst() }
        while name.contains("..") { name = name.replacing("..", with: ".") }
        let seconds = Int(executableDate?.timeIntervalSince1970 ?? 0)
        return (name.isEmpty ? "0" : name) + "+" + String(seconds)
    }
}
