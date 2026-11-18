import AppKit
import DrakkarHostDarwin
import DrakkarModel
import DrakkarTerminal

#if DEBUG
    // `Scripts/scenarios.sh --list`, `--changed` and its private ssh folder (`--ssh-folder`) ask the binary about its
    // scenarios; no app starts for that.
    if let status = Scenarios.answerRequest() {
        exit(status)
    }
#endif
// Before anything logs: the background program and the MCP servers write to the same log.
LogBackends.install(DarwinLogBackend())
// The background program and the MCP servers share this binary, for Keychain and the bundle id of banners.
BackgroundCommands.answerIfAsked()

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
