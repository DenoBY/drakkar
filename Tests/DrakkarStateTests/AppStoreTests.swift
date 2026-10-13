import DrakkarState
import Testing

@MainActor
@Test("A new store has no projects")
func emptyStore() {
    #expect(AppStore().projects.isEmpty)
}
