import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

/// A path a window names lies in its project's places by its text with `..` taken out, whichever way it is written.
@Suite(.hangGuard)
struct ProjectPlacesTests {
    @Test func aPathCountsByItsTextAndDotDotThroughALinkByWhereTheSystemClimbs() async throws {
        let temp = try TempFolder()
        let project = try temp.folder("project")
        let elsewhere = try temp.folder("elsewhere")
        try FileManager.default.createSymbolicLink(
            at: project.appending(path: "linked"),
            withDestinationURL: elsewhere
        )
        let places = ProjectPlaces(layout: { _ in nil }, worktrees: { _ in [] })
        let root = PathKey.plain(project)
        let inside = [
            root, root + "/", root + "/linked/secret.txt", root + "/linked", root + "//a//b.txt", root + "/a/",
            root + "/./a", root + "/a/../b.txt",
        ]
        let outside = [
            root + "/..", root + "/../", root + "/a/../..", root + "/a/../../elsewhere/x", root + "//..//elsewhere",
            root + "/linked/..", root + "/linked/../x", root + "-other/x", "project/a.txt", "./a", "~/a", "",
        ]

        #expect(try await places.inside(inside, of: root) == inside.map { _ in true })
        for path in outside {
            #expect(try await places.inside([path], of: root) == [false], "\(path)")
        }
        #expect(try await places.inside([root + "/a"], of: nil) == [false])
    }
}
