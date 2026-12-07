import DrakkarCore
import DrakkarModel
import Foundation
import Testing

struct PictureKindTests {
    @Test(
        "The extension says how the viewer shows a file, case ignored",
        arguments: [
            ("logo.png", PictureKind?.some(.raster)), ("photo.JPG", .raster), ("a.jpeg", .raster),
            ("spin.gif", .raster), ("a.webp", .raster), ("a.bmp", .raster), ("scan.tif", .raster),
            ("scan.tiff", .raster), ("IMG_1.HEIC", .raster), ("favicon.ico", .raster), ("App.icns", .raster),
            ("assets/mark.svg", .svg), ("docs/spec.pdf", .pdf), ("notes.txt", nil), ("Makefile", nil),
            (".png", nil), ("archive.zip", nil), ("budget.xlsx", nil), ("demo.mp4", nil), ("intro.webm", nil),
        ]
    )
    func kinds(path: String, kind: PictureKind?) {
        #expect(PictureKind.of(path) == kind)
    }

    @Test("Images and PDF are only viewed; an SVG is text")
    func viewOnly() {
        #expect(PictureKind.raster.isViewOnly)
        #expect(PictureKind.pdf.isViewOnly)
        #expect(!PictureKind.svg.isViewOnly)
    }

    @Test("Every image extension gets the image icon")
    func imageIcons() {
        for name in [
            "a.png", "a.jpg", "a.jpeg", "a.gif", "a.webp", "a.bmp", "a.tif", "a.tiff", "a.heic", "a.ico", "a.icns",
        ] {
            #expect(FileType.of(name) == .image, "\(name)")
        }
        #expect(FileType.of("spec.pdf") == nil)
    }

    @Test("The sentence names the file and why it shows no picture")
    func sentences() {
        #expect(UnviewablePicture.notImage.sentence(name: "broken.png") == "broken.png can't be shown as an image")
        #expect(UnviewablePicture.notPDF.sentence(name: "spec.pdf") == "spec.pdf can't be shown as a PDF")
        #expect(UnviewablePicture.locked.sentence(name: "spec.pdf") == "spec.pdf is locked with a password")
        let svg = UnviewablePicture.notSVG(detail: UnviewablePicture.noSize)
        #expect(svg.sentence(name: "badge.svg") == "badge.svg is not valid SVG")
        #expect(svg.detail == "it has no width, height or viewBox")
        #expect(UnviewablePicture.notImage.detail == nil)
    }

    @Test("A file's type is its extension in capitals, none without one")
    func typeNames() {
        #expect(UnreadableText.typeName(of: "assets/broken.png") == "PNG")
        #expect(UnreadableText.typeName(of: "dist/app.zip") == "ZIP")
        #expect(UnreadableText.typeName(of: "bin/tool") == nil)
        #expect(UnreadableText.typeName(of: ".DS_Store") == nil)
    }

    @Test("Well-formed XML has no syntax error")
    func wellFormed() {
        #expect(
            SVGSyntaxError.find(in: Data(#"<svg viewBox="0 0 4 4"><rect width="4" height="4"/></svg>"#.utf8)) == nil
        )
    }

    @Test("An element left open before another's end tag is named with both tags and the place")
    func notClosedBefore() throws {
        let svg = """
            <svg viewBox="0 0 56 40">
              <rect width="10" height="10"/>
              <g>
                <circle cx="5" cy="5" r="3" fill="#CC7832">
            </svg>
            """
        let error = try #require(SVGSyntaxError.find(in: Data(svg.utf8)))
        #expect(error.line == 5)
        #expect(error.reason == "<circle> is not closed before </svg>")
        #expect(error.description.hasPrefix("Line 5, column "))
    }

    @Test("An element open at the end of the file is not closed")
    func notClosedAtEnd() throws {
        let error = try #require(SVGSyntaxError.find(in: Data("<svg><g>\n".utf8)))
        #expect(error.reason == "<g> is not closed")
        let root = try #require(SVGSyntaxError.find(in: Data("<svg><g></g>".utf8)))
        #expect(root.reason == "<svg> is not closed")
        let before = try #require(SVGSyntaxError.find(in: Data("<svg><g></g><g></svg>".utf8)))
        #expect(before.reason == "<g> is not closed before </svg>")
    }

    @Test("Content after the root element is named as such")
    func afterRoot() throws {
        let error = try #require(SVGSyntaxError.find(in: Data("<svg></svg>junk".utf8)))
        #expect(error.reason == "content after the root element")
    }

    @Test("Other breaks say the XML is not well-formed; an empty file says it is empty")
    func otherBreaks() throws {
        let entity = try #require(SVGSyntaxError.find(in: Data("<svg>&nbsp;</svg>".utf8)))
        #expect(entity.reason == "the XML is not well-formed")
        let empty = try #require(SVGSyntaxError.find(in: Data(" \n".utf8)))
        #expect(empty.reason == "the file is empty")
    }
}
