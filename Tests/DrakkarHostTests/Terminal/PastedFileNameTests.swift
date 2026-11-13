import DrakkarHost
import Testing

struct PastedFileNameTests {
    @Test(arguments: [
        ("image.png", "image.png"),
        ("Screenshot 2026-11-09 at 10.00.00.png", "Screenshot_2026-11-09_at_10.00.00.png"),
        ("/Users/me/Desktop/plan v2.pdf", "plan_v2.pdf"),
        ("скриншот 截图.png", "скриншот_截图.png"),
        ("it's $(rm -rf ~).png", "it_s___rm_-rf___.png"),
        ("..", "paste"),
        (".hidden.png", "hidden.png"),
        ("", "paste"),
        ("/", "paste"),
    ])
    func nameIsOneWordOfThePath(given: String, kept: String) {
        #expect(PastedFileName.clean(given) == kept)
    }

    @Test
    func longNameKeepsItsExtension() {
        let name = String(repeating: "a", count: 300) + ".png"
        let cleaned = PastedFileName.clean(name)
        #expect(cleaned.count == 100)
        #expect(cleaned.hasSuffix("aaa.png"))
    }
}
