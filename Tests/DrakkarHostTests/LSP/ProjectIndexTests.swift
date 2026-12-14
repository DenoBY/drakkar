import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

@Suite("Project index")
struct ProjectIndexTests {
    let folder: TempFolder
    var root: String { folder.url.path(percentEncoded: false) }

    init() throws {
        folder = try TempFolder()
    }

    func makeFolder(_ path: String) throws {
        try FileManager.default.createDirectory(atPath: root + "/" + path, withIntermediateDirectories: true)
    }

    @Test("A Swift project without the index of a build is not ready; other languages always are")
    func noBuild() throws {
        try makeFolder(".build/debug")
        #expect(!ProjectIndex.isReady(language: "swift", root: root))
        #expect(ProjectIndex.isReady(language: "python", root: root))
    }

    @Test(
        "SwiftPM's and sourcekit-lsp's own index stores make a Swift project ready",
        arguments: [
            ".build/debug/index/store", ".build/arm64-apple-macosx/debug/index/store",
            ".build/index-build/debug/index/store",
        ]
    )
    func swiftPMIndex(store: String) throws {
        try makeFolder(store)
        #expect(ProjectIndex.isReady(language: "swift", root: root))
    }

    @Test("An Xcode project is ready once the DerivedData its buildServer.json names holds an index")
    func xcodeIndex() throws {
        let derived = root + "/DerivedData/App-abc"
        try #"{"build_root": "\#(derived)", "scheme": "App"}"#.write(
            toFile: root + "/buildServer.json",
            atomically: true,
            encoding: .utf8
        )
        #expect(!ProjectIndex.isReady(language: "swift", root: root))
        try makeFolder("DerivedData/App-abc/Index.noindex/DataStore")
        #expect(ProjectIndex.isReady(language: "swift", root: root))
    }
}
