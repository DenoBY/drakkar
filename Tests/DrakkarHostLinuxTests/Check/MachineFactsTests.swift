import Foundation
import Testing

@testable import DrakkarHostLinux

/// What a Linux machine tells Settings › Machines of itself: the system's name and the time zone's.
struct MachineFactsTests {
    @Test func theSystemIsThePrettyNameOfOSReleaseWithoutItsQuotes() {
        let ubuntu = """
            NAME="Ubuntu"
            VERSION_ID="24.04"
            PRETTY_NAME="Ubuntu 24.04.1 LTS"
            ID=ubuntu
            """
        #expect(MachineFacts.prettyName(in: ubuntu) == "Ubuntu 24.04.1 LTS")
        #expect(MachineFacts.prettyName(in: "PRETTY_NAME='Alpine Linux v3.20'\n") == "Alpine Linux v3.20")
        #expect(MachineFacts.prettyName(in: "PRETTY_NAME=Gentoo\n") == "Gentoo")
        #expect(MachineFacts.prettyName(in: "NAME=\"Debian GNU/Linux\"\nPRETTY_NAME=\n") == nil)
        #expect(MachineFacts.prettyName(in: "NAME=Arch\n") == nil)
    }

    @Test func theZoneIsNamedByTZOrThePathUnderZoneinfo() {
        #expect(MachineFacts.zoneName(ofTZ: ":Europe/Berlin") == "Europe/Berlin")
        #expect(MachineFacts.zoneName(ofTZ: "Europe/Berlin") == "Europe/Berlin")
        #expect(MachineFacts.zoneName(ofTZ: ":/usr/share/zoneinfo/Etc/UTC") == "Etc/UTC")
        // A POSIX rule names itself.
        #expect(MachineFacts.zoneName(ofTZ: "CET-1CEST,M3.5.0,M10.5.0/3") == "CET-1CEST,M3.5.0,M10.5.0/3")
        #expect(MachineFacts.zoneName(ofLink: "/usr/share/zoneinfo/America/New_York") == "America/New_York")
        #expect(MachineFacts.zoneName(ofLink: "../usr/share/zoneinfo/UTC") == "UTC")
        #expect(MachineFacts.zoneName(ofLink: "/etc/zoneinfo/") == nil)
        #expect(MachineFacts.zoneName(ofLink: "/var/db/timezone/localtime") == nil)
    }
}
