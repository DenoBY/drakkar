import AppKit
import DrakkarHost
import DrakkarServices
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("File tabs: the copy's name")
struct FileTabCopyTests {
    /// Every view under `view`, depth first.
    private func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    /// The texts the strip shows: labels not hidden and not empty.
    private func shownTexts(in strip: NSView) -> Set<String> {
        Set(
            descendants(of: strip).compactMap { $0 as? TextLabel }
                .filter { !$0.isHiddenOrHasHiddenAncestor && !$0.stringValue.isEmpty }
                .map(\.stringValue)
        )
    }

    /// The tab whose tooltip ends with `path`.
    private func tab(_ path: String, in strip: NSView) throws -> NSView {
        try #require(descendants(of: strip).first { $0.toolTip?.hasSuffix(" · \(path)") == true })
    }

    @Test("A tab names its copy unless it is the main checkout, whatever the tree shows; the tooltip always does")
    func copyUnlessMain() async throws {
        let project = try BenchProject(name: "shop")
        defer { project.remove() }
        let other = project.base.appending(path: "other-copy", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let files = FilesStore(
            project: project.store,
            services: FilesServices(
                files: DiskFiles(runner: SystemProcessRunner()),
                languageServers: { root in
                    LanguageServerPool(
                        repositoryRoot: root.path(percentEncoded: false),
                        locator: LanguageServerLocator.standard(),
                        machine: NoLanguageServerMachine(),
                        files: DiskFiles(runner: SystemProcessRunner())
                    )
                }
            )
        )
        let mainName = files.name(of: project.root)
        files.tabs = [
            EditorDocument(copy: project.root, path: "a.swift"),
            EditorDocument(copy: other, path: "b.swift"),
        ]
        let strip = FileTabStrip(store: files)
        let window = Bench.window(with: strip, size: NSSize(width: 900, height: 36))
        defer { window.close() }
        Bench.settle(window)

        for shownCopy in [project.root, other] {
            files.showCopy(shownCopy)
            await Bench.drain()
            Bench.settle(window)
            let shown = shownTexts(in: strip)
            #expect(shown.contains("a.swift") && shown.contains("b.swift"))
            #expect(!shown.contains(mainName))
            #expect(shown.contains("other-copy"))
            #expect(try tab("a.swift", in: strip).toolTip == "\(mainName) · a.swift")
            #expect(try tab("b.swift", in: strip).toolTip == "other-copy · b.swift")
        }
    }
}
