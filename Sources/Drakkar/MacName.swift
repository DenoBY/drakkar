import Foundation

nonisolated enum MacName {
    static var current: String { Host.current().localizedName ?? "Mac" }
}
