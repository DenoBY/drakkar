import Testing

@testable import DrakkarTerminal

struct TerminalRuntimeTests {
    @Test
    func callbacksRunOffTheMainThread() async {
        // Off main, as libghostty calls them: a callback that inherited main-actor isolation traps here.
        await Task.detached {
            let userdata = UnsafeMutableRawPointer.allocate(byteCount: 1, alignment: 1)
            defer { userdata.deallocate() }
            let runtime = TerminalApp.runtime(userdata: userdata)
            runtime.wakeup_cb(nil)
            runtime.close_surface_cb?(nil, false)
        }.value
    }
}
