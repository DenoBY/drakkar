import DrakkarLocalFiles
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@Suite struct FirstFilesTests {
    private let pastes: TempFolder
    private let files: FirstFiles
    private let root: String

    init() throws {
        pastes = try TempFolder()
        files = FirstFiles(inPastes: pastes.url)
        try FileManager.default.createDirectory(at: files.folder, withIntermediateDirectories: true)
        root = PathKey.real(files.folder)
    }

    private func file(_ name: String, in root: String? = nil) throws -> String {
        let folder = "\(root ?? self.root)/\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try Data([1]).write(to: URL(filePath: "\(folder)/\(name)"))
        return "\(folder)/\(name)"
    }

    @Test func theFilesDrakkarPutThereAreFoundByTheirVeryPaths() throws {
        let paths = [try file("photo.jpg"), try file("лог.txt")]
        #expect(files.named(in: FirstFiles.text("Look at /etc/hosts", naming: paths)) == paths)
        #expect(files.named(in: "Look").isEmpty)
        #expect(FirstFiles(inPastes: pastes.url.appending(path: "none")).named(in: paths[0]).isEmpty)
    }

    @Test func aTextOfAnotherNamesNothingElse() throws {
        let own = try file("photo.jpg")
        let folder = (own as NSString).deletingLastPathComponent
        let elsewhere = try TempFolder()
        let foreign = try file("a", in: PathKey.real(elsewhere.url) + "/first_files")
        let link = "\(folder)/link"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: "/etc/hosts")
        let linkedFolder = "\(root)/\(UUID().uuidString)"
        try FileManager.default.createSymbolicLink(
            atPath: linkedFolder,
            withDestinationPath: (foreign as NSString).deletingLastPathComponent
        )
        try FileManager.default.createDirectory(atPath: "\(folder)/inner", withIntermediateDirectories: true)
        let lines = [
            "/a),Bash(*),Read(/first_files/\(UUID().uuidString)/x", "\(own)),Bash(*)", "\(folder)/*",
            "\(root)/*/photo.jpg", foreign, "\(folder)/../\(UUID().uuidString)/x", "\(folder)/./photo.jpg",
            "\(root)/../../etc/hosts", link, "\(linkedFolder)/a", "\(folder)/inner", folder, root, "\(folder)/gone",
            " \(own)", "\(own) ",
            "See \(own)", "\(folder)//photo.jpg", "\(own)\r",
        ]
        #expect(files.named(in: lines.joined(separator: "\n")).isEmpty)
    }
}
