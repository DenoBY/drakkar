import DrakkarModel
import DrakkarProtocol

#if canImport(Musl)
    import Musl
#elseif canImport(Glibc)
    import Glibc
#endif

/// What a Linux machine tells of itself for Settings › Machines: its distribution, whether systemd runs it, its time
/// zone's name, how many other machines share its home.
enum MachineFacts {
    /// Looks now.
    ///
    /// - Parameters:
    ///   - environment: The variables the time zone may be in.
    ///   - folder: The host's folder, whose machines tell who shares the home; `nil` when there is none.
    /// - Returns: What the machine tells.
    static func current(environment: [String: String], folder: HostFolder?) -> HostMachine {
        HostMachine(
            system: system(),
            systemd: access("/run/systemd/system", F_OK) == 0,
            timeZone: timeZone(environment: environment),
            homeSharedWith: folder?.otherMachineKeys().count
        )
    }

    /// `PRETTY_NAME` of `/etc/os-release`, as the setup's check shows it; `nil` without one.
    static func system() -> String? {
        guard let bytes = try? POSIX.readAll("/etc/os-release"), let text = String(validating: bytes, as: UTF8.self)
        else { return nil }
        return prettyName(in: text)
    }

    /// The value of `PRETTY_NAME=` in the text of an `os-release` file, its quotes taken off.
    static func prettyName(in text: String) -> String? {
        for line in text.split(separator: "\n") where line.hasPrefix("PRETTY_NAME=") {
            var value = line.dropFirst("PRETTY_NAME=".count)
            if let first = value.first, first == "\"" || first == "'", value.count >= 2, value.last == first {
                value = value.dropFirst().dropLast()
            }
            return value.isEmpty ? nil : String(value)
        }
        return nil
    }

    /// The zone the machine's clock shows: `TZ`, else `/etc/timezone`, else the zone `/etc/localtime` links to.
    ///
    /// The host has no time zone database to resolve the name with; the Mac does.
    static func timeZone(environment: [String: String]) -> String? {
        if let tz = environment["TZ"].map(zoneName(ofTZ:)), !tz.isEmpty { return tz }
        if let bytes = try? POSIX.readAll("/etc/timezone"), let text = String(validating: bytes, as: UTF8.self) {
            let name = text.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
            if !name.isEmpty { return name }
        }
        return POSIX.readLink("/etc/localtime").flatMap(zoneName(ofLink:))
    }

    /// The name in `TZ`: `:Europe/Berlin` and a path under `zoneinfo` name the zone, a POSIX rule names itself.
    static func zoneName(ofTZ value: String) -> String {
        let name = value.hasPrefix(":") ? String(value.dropFirst()) : value
        return zoneName(ofLink: name) ?? name
    }

    /// The zone of a path under a `zoneinfo` folder, such as `/usr/share/zoneinfo/Etc/UTC`; `nil` for another path.
    static func zoneName(ofLink path: String) -> String? {
        let marker = Array("zoneinfo/".utf8)
        let bytes = Array(path.utf8)
        guard bytes.count > marker.count else { return nil }
        let starts = 0...(bytes.count - marker.count)
        guard let start = starts.first(where: { bytes[$0..<($0 + marker.count)].elementsEqual(marker) }) else {
            return nil
        }
        let name = bytes[(start + marker.count)...]
        return name.isEmpty ? nil : String(validating: name, as: UTF8.self)
    }
}

extension LinuxPlatform {
    package func machineFacts() async -> HostMachine {
        MachineFacts.current(
            environment: getenv("TZ").map { ["TZ": String(cString: $0)] } ?? [:],
            folder: try? HostFolder.ofCurrentUser()
        )
    }
}
