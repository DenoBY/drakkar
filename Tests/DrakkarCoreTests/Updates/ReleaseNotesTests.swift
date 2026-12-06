import DrakkarCore
import Testing

@Suite("Release notes of an appcast item")
struct ReleaseNotesTests {
    @Test("The site's groups: a heading over its changes, entities read")
    func groups() {
        let notes = ReleaseNotes(
            appcastDescription: "<h3>New</h3><ul><li>Drakkar&apos;s own update window</li></ul>"
                + "<h3>Fixed</h3><ul><li>A &lt;tag&gt; &amp; a quote&#39;s end</li><li>Second\n   line</li></ul>"
        )
        #expect(
            notes.groups == [
                .init(heading: "New", lines: ["Drakkar's own update window"]),
                .init(heading: "Fixed", lines: ["A <tag> & a quote's end", "Second line"]),
            ]
        )
        #expect(notes.lines.count == 3)
    }

    @Test("A release with one summary line has a group without a heading")
    func summary() {
        let notes = ReleaseNotes(appcastDescription: "<p>The first public beta.</p>")
        #expect(notes.groups == [.init(heading: nil, lines: ["The first public beta."])])
    }

    @Test("Tags inside a change are dropped; empty groups and unknown tags leave nothing")
    func stray() {
        let notes = ReleaseNotes(appcastDescription: "<div><h3>Empty</h3><ul><li>See <b>Settings</b></li></ul></div>")
        #expect(notes.groups == [.init(heading: "Empty", lines: ["See Settings"])])
        #expect(ReleaseNotes(appcastDescription: "<h3>Only</h3>").isEmpty)
        #expect(ReleaseNotes(appcastDescription: "").isEmpty)
    }

    @Test("Plain text gives a change per line")
    func plainText() {
        let notes = ReleaseNotes(appcastDescription: "One\n\n  Two  \n", isPlainText: true)
        #expect(notes.lines == ["One", "Two"])
    }
}
