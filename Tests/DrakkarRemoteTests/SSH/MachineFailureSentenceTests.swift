import DrakkarModel
import DrakkarRemote
import Testing

@Suite("A failure of ssh or of the install in words for the machine screens")
struct MachineFailureSentenceTests {
    @Test("ssh's failure says why, and one of this Mac's own says what kept ssh from starting")
    func ssh() {
        #expect(ErrorText.of(SSHFailure.timedOut) == "The server stopped answering.")
        #expect(ErrorText.of(SSHFailure.unreachable("Connection refused")) == "Connection refused")
        #expect(ErrorText.of(SSHFailure.local(.launchFailed("no such file"))) == "ssh did not start: no such file")
    }

    @Test("An install's failure says why, an ssh failure on the way in ssh's words")
    func install() {
        #expect(ErrorText.of(HostInstallFailure.noHome) == "The user has no home folder on the server.")
        #expect(ErrorText.of(HostInstallFailure.ssh(.timedOut)) == "The server stopped answering.")
        #expect(
            ErrorText.of(HostInstallFailure.notEnoughSpace(free: 512 << 20, needed: 1 << 30))
                == "512 MB free on the server; drakkar-host needs 1 GB."
        )
    }
}
