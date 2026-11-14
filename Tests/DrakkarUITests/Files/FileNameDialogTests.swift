import AppKit
import DrakkarCore
import DrakkarHost
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("Rename… and New file…: the title, the field, the line under it and the keys", .hangGuard)
struct FileNameDialogTests {
    private struct Shown {
        let bench: BenchProject
        let files: FilesStore
        let form: FileNameForm
        let dialog: DialogView
        let field: NSTextField
        let window: NSWindow

        func views<View: NSView>(of type: View.Type) -> [View] {
            FileNameDialogTests.descendants(of: dialog).compactMap { $0 as? View }
        }
        func button(_ title: String) -> ChromeButton? { views(of: ChromeButton.self).first { $0.title == title } }
        var box: Checkbox? { views(of: Checkbox.self).first }
        /// The visible text of the card, without what is hidden.
        var texts: [String] {
            views(of: NSTextField.self).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.isEditable }
                .map(\.stringValue).filter { !$0.isEmpty }
        }
        var editor: NSTextView? { field.currentEditor() as? NSTextView }

        func close() {
            form.cancel()
            dialog.close()
            window.close()
            bench.remove()
        }
    }

    private static func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    /// The dialog of a form that `begin` opens on a project holding `conn.py` and `src/session.py`.
    private func show(_ begin: (FilesStore) -> Void) async throws -> Shown {
        let bench = try BenchProject(name: "shop")
        let root = bench.root
        try "x".write(to: root.appending(path: "conn.py"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: root.appending(path: "src"), withIntermediateDirectories: true)
        try "x".write(to: root.appending(path: "src/session.py"), atomically: true, encoding: .utf8)
        let files = FilesStore(
            project: bench.store,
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
        begin(files)
        let form = try #require(files.fileNameForm)
        await form.reading?.value
        let (dialog, focus) = FileNameDialog.make(form)
        let window = OffscreenWindow(size: NSSize(width: 900, height: 700), styleMask: [.titled, .resizable])
        dialog.show(in: window, focus: focus)
        await Bench.drain()
        Bench.settle(window)
        let field = try #require(focus as? NSTextField)
        return Shown(bench: bench, files: files, form: form, dialog: dialog, field: field, window: window)
    }

    private func type(_ text: String, into shown: Shown) async throws {
        let delegate = try #require(shown.field.delegate)
        shown.field.stringValue = text
        delegate.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: shown.field))
        await Bench.drain()
        Bench.settle(shown.window)
    }

    @Test("Rename file: its title, the whole name selected, 440 wide, Rename off until the name changes")
    func renameFile() async throws {
        let shown = try await show { $0.beginRename("conn.py", isFolder: false) }
        defer { shown.close() }
        #expect(shown.texts.contains("Rename file 'conn.py'"))
        #expect(shown.dialog.hintText == "↵ rename · Esc cancel")
        #expect(shown.dialog.frame.width == FilesMetrics.deleteDialogWidth)
        #expect(shown.editor?.selectedRange() == NSRange(location: 0, length: 7))
        #expect(shown.button("Rename")?.isEnabled == false)
        try await type("link.py", into: shown)
        #expect(shown.button("Rename")?.isEnabled == true)
    }

    @Test("A long name ends in … inside the card; a new file names its folder at the end of the title row")
    func titleRow() async throws {
        let long = String(repeating: "a", count: 120) + ".py"
        let shown = try await show { $0.beginRename(long, isFolder: false) }
        defer { shown.close() }
        let title = try #require(shown.views(of: TextLabel.self).first { $0.stringValue.hasPrefix("Rename file") })
        #expect(title.superview?.convert(title.frame, to: shown.dialog).maxX ?? .infinity <= shown.dialog.bounds.maxX)

        let new = try await show { $0.beginNewFile(in: "src") }
        defer { new.close() }
        #expect(new.texts.contains("New file"))
        #expect(new.dialog.hintText == "↵ create · Esc cancel")
        let folder = try #require(new.views(of: TextLabel.self).first { $0.stringValue == "src" })
        let right = folder.convert(folder.bounds, to: new.dialog).maxX
        #expect(abs(right - (new.dialog.bounds.maxX - DesignTokens.Space.s16)) < 0.5)
        #expect(new.field.stringValue.isEmpty)
        #expect(new.field.placeholderAttributedString?.string == "name.py or folder/name.py")
        #expect(new.box?.isHidden == true)
        #expect(new.button("Create")?.isEnabled == false)

        let root = try await show { $0.beginNewFile(in: "") }
        defer { root.close() }
        #expect(!root.views(of: TextLabel.self).contains { $0.stringValue == "src" })
    }

    @Test("A name taken meanwhile is said in red when applied, and the form stays open")
    func takenName() async throws {
        let shown = try await show { $0.beginRename("src/session.py", isFolder: false) }
        defer { shown.close() }
        try "x".write(
            to: shown.bench.root.appending(path: "src/taken.py"),
            atomically: true,
            encoding: .utf8
        )
        shown.form.name = "taken.py"
        await shown.form.apply()
        await Bench.drain()
        Bench.settle(shown.window)
        #expect(shown.texts.contains("taken.py already exists in src"))
        #expect(shown.button("Rename")?.isEnabled == false)
        let field = try #require(shown.views(of: FieldBox.self).first)
        #expect(field.border == Theme.Color.statusError)
        #expect(shown.files.fileNameForm === shown.form)
    }

    @Test("Without a server the box is off and says why, in line with its label")
    func boxOff() async throws {
        let shown = try await show { $0.beginRename("conn.py", isFolder: false) }
        defer { shown.close() }
        let box = try #require(shown.box)
        #expect(!box.isEnabled)
        #expect(!box.isOn)
        let reason = try #require(shown.form.referencesUnavailable)
        let line = try #require(shown.views(of: TextLabel.self).first { $0.stringValue == reason })
        #expect(!line.isHiddenOrHasHiddenAncestor)
        let indent = line.convert(line.bounds, to: box.superview).minX - box.frame.minX
        #expect(abs(indent - (Metrics.checkboxSize + DesignTokens.Space.s8)) < 0.5)
    }

    @Test("Waiting: the field is read only and muted, says so under it, and Esc in the field still cancels")
    func waiting() async throws {
        let shown = try await show { $0.beginRename("conn.py", isFolder: false) }
        defer { shown.close() }
        try await type("link.py", into: shown)
        shown.form.stage = .waiting
        shown.form.showsUpdatingReferences = true
        await Bench.drain()
        Bench.settle(shown.window)
        let editor = try #require(shown.editor)
        #expect(!editor.isEditable)
        #expect(shown.window.firstResponder === editor)
        #expect(!shown.field.isEditable)
        #expect(editor.textColor == Theme.Color.textMuted.nsColor)
        let field = try #require(shown.views(of: FieldBox.self).first)
        #expect(field.border == Theme.Color.borderControl)
        #expect(shown.texts.contains("Updating references…"))
        #expect(shown.button("Rename")?.isEnabled == false)
        #expect(shown.box?.isEnabled == false)

        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        #expect(shown.files.fileNameForm == nil)
        #expect(!FileManager.default.fileExists(atPath: shown.form.copy.appending(path: "link.py").path))
    }

    @Test("The field takes typing again after the disk refused, which keeps the form open")
    func refused() async throws {
        let shown = try await show { $0.beginRename("conn.py", isFolder: false) }
        defer { shown.close() }
        try await type("link.py", into: shown)
        shown.form.stage = .waiting
        await Bench.drain()
        shown.form.stage = .typing
        shown.form.diskProblem = FileNameProblem(parts: [.words("Could not rename "), .name("conn.py"), .words(": no")])
        await Bench.drain()
        Bench.settle(shown.window)
        #expect(shown.editor?.isEditable == true)
        #expect(shown.field.isEditable)
        #expect(shown.texts.contains("Could not rename conn.py: no"))
    }

    @Test("A click on the box leaves the keyboard and the selection in the field")
    func boxKeepsField() async throws {
        let shown = try await show { $0.beginRename("conn.py", isFolder: false) }
        defer { shown.close() }
        shown.form.referencesUnavailable = nil
        await Bench.drain()
        Bench.settle(shown.window)
        let box = try #require(shown.box)
        let editor = try #require(shown.editor)
        let wasOn = box.isOn
        let event = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: box.convert(NSPoint(x: box.bounds.midX, y: box.bounds.midY), to: nil),
                modifierFlags: [],
                timestamp: 0,
                windowNumber: shown.window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1
            )
        )
        // The window hands the keyboard only to a view that accepts it.
        #expect(!box.acceptsFirstResponder)
        box.mouseDown(with: event)
        #expect(box.isOn != wasOn)
        #expect(shown.form.updatesReferences == box.isOn)
        #expect(shown.window.firstResponder === editor)
        #expect(editor.selectedRange() == NSRange(location: 0, length: 7))
    }
}
