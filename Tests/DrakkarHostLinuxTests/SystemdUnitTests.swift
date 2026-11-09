import Testing

@testable import DrakkarHostLinux

/// The systemd user unit of the daemon, as `drakkar-host` writes it.
struct SystemdUnitTests {
    @Test func instanceNameEscapesWhatAUnitNameCannotHold() {
        #expect(SystemdUnit.instance("0.0.0+1edd0201.dirty") == "drakkar-host@0.0.0\\x2b1edd0201.dirty.service")
        #expect(SystemdUnit.isInstance("drakkar-host@dev.service"))
        #expect(!SystemdUnit.isInstance("drakkar-host@.service"))
    }

    @Test func folderIsQuotedForExecStart() throws {
        let unit = try #require(SystemdUnit.template(hostFolder: "/home/a b/100%/$x\"y\\z/.drakkar-host"))
        #expect(
            unit.contains(
                "ExecStart=\"/home/a b/100%%/$$x\\\"y\\\\z/.drakkar-host/bin/%I/drakkar-host\" daemon --replace\n"
            )
        )
        #expect(unit.contains("KillMode=mixed\n"))
        #expect(SystemdUnit.template(hostFolder: "/home/a\nb") == nil)
    }
}
