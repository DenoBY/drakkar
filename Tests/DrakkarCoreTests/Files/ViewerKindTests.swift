import DrakkarCore
import Testing

struct ViewerKindTests {
    @Test(
        "The extension says how the viewer shows a spreadsheet or a video, case ignored",
        arguments: [
            ("budget.xlsx", ViewerKind?.some(.spreadsheet)), ("Macros.XLSM", .spreadsheet),
            ("reports/template.xltx", .spreadsheet), ("demo.mp4", .video), ("Clip.MOV", .video),
            ("talk.m4v", .video), ("intro.webm", .unplayableVideo), ("movie.MKV", .unplayableVideo),
            ("old.avi", .unplayableVideo), ("old.xls", nil), ("plan.numbers", nil), ("orders.csv", nil),
            ("logo.png", nil), ("song.mp3", nil), (".mp4", nil), ("Makefile", nil),
        ]
    )
    func kinds(path: String, kind: ViewerKind?) {
        #expect(ViewerKind.of(path) == kind)
    }

    @Test("Spreadsheets and videos stay out of the picture viewer and the CSV table")
    func apart() {
        for name in ["budget.xlsx", "macros.xlsm", "report.xltx", "demo.mp4", "intro.webm"] {
            #expect(PictureKind.of(name) == nil, "\(name)")
            #expect(!TableFile.isTable(name), "\(name)")
        }
    }
}
