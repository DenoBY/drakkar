import DrakkarCore
import Foundation
import Testing

@Suite("Launch arguments")
struct LaunchArgumentsTests {
    private let here = URL(filePath: "/Users/dev/Projects/", directoryHint: .isDirectory)

    private func paths(_ arguments: [String]) -> [String] {
        LaunchArguments.paths(
            in: ["/Applications/Drakkar.app/Contents/MacOS/Drakkar"] + arguments,
            currentDirectory: here
        )
        .map { $0.path(percentEncoded: false) }
    }

    @Test("Absolute paths stay, relative ones resolve against the launch folder")
    func resolvesPaths() {
        #expect(
            paths(["/Users/dev/Projects/sundial", "app", "../other/"]) == [
                "/Users/dev/Projects/sundial/", "/Users/dev/Projects/app/", "/Users/dev/other/",
            ]
        )
    }

    @Test("The executable, defaults pairs, -psn and empty arguments are not paths")
    func skipsOptions() {
        #expect(paths([]).isEmpty)
        #expect(paths(["-NSDocumentRevisionsDebugMode", "YES", "app"]) == ["/Users/dev/Projects/app/"])
        #expect(paths(["-psn_0_12345", "", "app"]) == ["/Users/dev/Projects/app/"])
        #expect(paths(["app", "-ApplePersistenceIgnoreState"]) == ["/Users/dev/Projects/app/"])
    }
}
