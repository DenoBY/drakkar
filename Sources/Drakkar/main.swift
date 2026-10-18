import AppKit
import DrakkarTerminal

// `Scripts/scenarios.sh --list` asks the binary for its scenarios; no app starts for that.
if let listing = Scenarios.requestedListing() {
    ScenarioOutput.line(listing)
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
