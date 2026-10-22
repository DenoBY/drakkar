import AppKit
import DrakkarTerminal

// `Scripts/scenarios.sh --list` and `--changed` ask the binary about its scenarios; no app starts for that.
if let status = Scenarios.answerRequest() {
    exit(status)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
