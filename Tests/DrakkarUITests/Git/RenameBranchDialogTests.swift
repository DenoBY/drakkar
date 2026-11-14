import AppKit
import DrakkarHost
import DrakkarServices
import DrakkarTestSupport
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("Rename branch: the keys that rename, the Rename button and Use name-2", .hangGuard)
struct RenameBranchDialogTests {
    private static let returnKey: UInt16 = 36

    /// The form on a repository with `feature/order-0-coupon` and `feature/order-1-coupon` on no remote and
    /// `feature/cart-0-total` tracking `origin/feature/cart-0-total`; nothing reaches origin, as the form only reads
    /// the refs it has.
    private struct Form {
        let bench: BenchProject
        let store: BranchRenameStore
        let dialog: DialogView
        let field: NSTextField
        let window: NSWindow
        /// How many times the form asked to rename.
        let renames: Counter

        var rename: ChromeButton? {
            RenameBranchDialogTests.views(of: ChromeButton.self, in: dialog).first { $0.title == "Rename" }
        }
        var box: Checkbox? { RenameBranchDialogTests.views(of: Checkbox.self, in: dialog).first }
        /// The grey line of where the branch is.
        var note: String? {
            RenameBranchDialogTests.views(of: TextLabel.self, in: dialog).first { $0.stringValue.hasPrefix("Tracks ") }?
                .stringValue
        }

        func close() {
            dialog.close()
            window.close()
            bench.remove()
        }
    }

    private final class Counter {
        var value = 0
    }

    private func form(_ branch: String) async throws -> Form {
        let bench = try BenchProject(name: "shop")
        try await bench.fill(commits: 3, local: 2, remote: 1, tags: 0)
        try await bench.run(["branch", "--track", "feature/cart-0-total", "origin/feature/cart-0-total"])
        return try await form(in: bench, branch)
    }

    /// The form for `branch` of `bench`, which the caller removes.
    private func form(in bench: BenchProject, _ branch: String) async throws -> Form {
        let log = GitLogStore(
            project: bench.store,
            services: GitScreenServices(details: bench.git, files: DiskFiles(runner: SystemProcessRunner()))
        )
        let store = BranchRenameStore(log: log, key: BranchKey(project: nil, ref: "refs/heads/\(branch)"))
        await store.load()
        let renames = Counter()
        let (dialog, focus) = RenameBranchDialog.make(store: store, onRename: { renames.value += 1 }, onCancel: {})
        let window = OffscreenWindow(size: NSSize(width: 900, height: 700), styleMask: [.titled, .resizable])
        dialog.show(in: window, focus: focus)
        await Bench.drain()
        let field = try #require(focus as? NSTextField)
        return Form(bench: bench, store: store, dialog: dialog, field: field, window: window, renames: renames)
    }

    /// Types `text` into the field and waits for its check.
    private func type(_ text: String, into form: Form) async throws {
        let delegate = try #require(form.field.delegate)
        form.field.stringValue = text
        delegate.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: form.field))
        await form.store.recheck()
        await Bench.drain()
    }

    /// Presses ↵ in the name field.
    private func returnInField(_ form: Form) throws {
        #expect(form.window.makeFirstResponder(form.field))
        let editor = try #require(form.field.currentEditor() as? NSTextView)
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    }

    private func press(_ modifiers: NSEvent.ModifierFlags) throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: modifiers,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: "\r",
                charactersIgnoringModifiers: "\r",
                isARepeat: false,
                keyCode: Self.returnKey
            )
        )
    }

    @Test("With Rename on origin too ↵ does not rename and ⌘↵ does, as the hint says")
    func commandReturnWithBox() async throws {
        let form = try await form("feature/cart-0-total")
        defer { form.close() }
        #expect(form.store.offersOrigin)
        #expect(form.box?.isHidden == false)
        #expect(form.box?.isOn == true)
        #expect(form.dialog.requiresCommandForDefault)
        #expect(form.dialog.hintText == "⌘↵ rename · Esc cancel")

        try await type("feature/cart-total", into: form)
        #expect(form.rename?.isEnabled == true)
        try returnInField(form)
        form.dialog.keyDown(with: try press([]))
        #expect(form.renames.value == 0)
        #expect(form.dialog.performKeyEquivalent(with: try press(.command)))
        #expect(form.renames.value == 1)
    }

    @Test("Without the box ↵ renames, and the hint names ↵")
    func returnWithoutBox() async throws {
        let form = try await form("feature/cart-0-total")
        defer { form.close() }
        try await type("feature/cart-total", into: form)
        let box = try #require(form.box)
        #expect(box.accessibilityPerformPress())
        await form.store.recheck()
        await Bench.drain()
        #expect(!form.store.renamesOnOrigin)
        #expect(!form.dialog.requiresCommandForDefault)
        #expect(form.dialog.hintText == "↵ rename · Esc cancel")
        try returnInField(form)
        #expect(form.renames.value == 1)

        let local = try await self.form("feature/order-0-coupon")
        defer { local.close() }
        #expect(!local.store.offersOrigin)
        #expect(local.box?.isHidden == true)
        #expect(local.dialog.hintText == "↵ rename · Esc cancel")
        try await type("feature/order-coupon", into: local)
        try returnInField(local)
        #expect(local.renames.value == 1)
    }

    @Test("The current name opens selected, and Rename is off while it stays")
    func unchangedName() async throws {
        let form = try await form("feature/order-0-coupon")
        defer { form.close() }
        #expect(form.field.stringValue == "feature/order-0-coupon")
        let editor = try #require(form.field.currentEditor())
        #expect(editor.selectedRange == NSRange(location: 0, length: ("feature/order-0-coupon" as NSString).length))
        #expect(form.rename?.isEnabled == false)
        try returnInField(form)
        #expect(form.dialog.performKeyEquivalent(with: try press(.command)))
        #expect(form.renames.value == 0)
    }

    @Test("A taken name turns Rename off, and Use name-2 puts the free one into the field")
    func takenName() async throws {
        let form = try await form("feature/order-0-coupon")
        defer { form.close() }
        try await type("feature/order-1-coupon", into: form)
        #expect(form.store.check == .takenLocally(suggestion: "feature/order-1-coupon-2", project: nil))
        #expect(form.rename?.isEnabled == false)
        let texts = Self.views(of: TextLabel.self, in: form.dialog).filter { !$0.isHiddenOrHasHiddenAncestor }
        #expect(texts.contains { $0.stringValue == "Taken: feature/order-1-coupon is already a local branch" })
        let use = try #require(
            Self.views(of: ChromeButton.self, in: form.dialog).first { $0.title == "Use feature/order-1-coupon-2" }
        )
        #expect(!use.isHiddenOrHasHiddenAncestor)
        use.onPress?()
        await form.store.recheck()
        await Bench.drain()
        #expect(form.field.stringValue == "feature/order-1-coupon-2")
        #expect(form.store.newName == "feature/order-1-coupon-2")
        #expect(form.rename?.isEnabled == true)
    }

    @Test("A branch tracking origin/main says origin's main branch stays there, which is why there is no box")
    func tracksOriginMain() async throws {
        let form = try await form("feature/cart-0-total")
        defer { form.close() }
        #expect(form.note == "Tracks origin/feature/cart-0-total.")

        try await form.bench.run(["update-ref", "refs/remotes/origin/main", "main"])
        try await form.bench.run(["branch", "--track", "fix", "origin/main"])
        let main = try await self.form(in: form.bench, "fix")
        defer {
            main.dialog.close()
            main.window.close()
        }
        #expect(main.box?.isHidden == true)
        #expect(main.note == "Tracks origin/main. origin/main is the main branch: it stays on origin.")
    }

    fileprivate static func views<T: NSView>(of type: T.Type, in view: NSView) -> [T] {
        view.subviews.flatMap { (($0 as? T).map { [$0] } ?? []) + views(of: type, in: $0) }
    }
}
