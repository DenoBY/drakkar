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

    /// The key of the app's Info.plist that holds its build, as `Scripts/package_app.sh` stamps it into the app and
    /// into the `drakkar-host` the app carries.
    package static let infoKey = "DrakkarBuild"

    /// The build of this Mac's app: the one its Info.plist holds, else, for an app `swift run` makes,
    /// ``mac(version:executableDate:)``.
    package static func app(_ bundle: Bundle = .main) -> String {
        let executableDate = bundle.executableURL.flatMap {
            try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        }
        return app(info: bundle.infoDictionary ?? [:], executableDate: executableDate)
    }

    /// The build of an app with this Info.plist.
    ///
    /// - Parameters:
    ///   - info: The app's Info.plist.
    ///   - executableDate: When the app's executable was written, for an app without a stamped build.
    /// - Returns: The build, valid by ``isValid(_:)``.
    package static func app(info: [String: Any], executableDate: Date?) -> String {
        if let stamped = info[infoKey] as? String, isValid(stamped) { return stamped }
        return mac(version: info["CFBundleShortVersionString"] as? String ?? "0.0.0", executableDate: executableDate)
    }

    /// The build of an app without a stamped one as its hosts' folder name: the version, then `+` and the seconds
    /// of its executable's date, which a local build changes while the version stays.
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
