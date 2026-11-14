import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHostLinux

/// The sandbox probe on this Linux machine, a container without bubblewrap or socat.
@Suite(.hangGuard)
struct SandboxProbeTests {
    @Test func readsTheKernelsSettingsAndFindsNoSandbox() async {
        // Every kernel the host runs on has the limit of user namespaces.
        #expect(SandboxProbe.settings().maxUserNamespaces != nil)
        let check = await SandboxProbe.current(processes: SpawnRunner())
        #expect(check.bwrap == (Executables.find("bwrap") != nil))
        #expect(check.socat == (Executables.find("socat") != nil))
        if !check.bwrap || !check.socat { #expect(!check.isReady) }
    }
}
