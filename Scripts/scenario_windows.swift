// Prints how many windows are on screen, for Scripts/scenarios.sh: inside a
// sandbox the window server lists none, and the scenarios' windows never appear.
import CoreGraphics

let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
print(windows.count)
