// Prints how many windows are on screen, for Scripts/scenarios.sh: inside a
// sandbox the window server lists none, and the scenarios' windows never appear.
// With --locked, prints yes while the screen is locked: no window of a scenario
// shows then, and caffeinate cannot unlock it.
import CoreGraphics

if CommandLine.arguments.dropFirst().first == "--locked" {
    let session = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
    print(session["CGSSessionScreenIsLocked"] as? Bool == true ? "yes" : "no")
} else {
    let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    print(windows.count)
}
