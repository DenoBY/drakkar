import DrakkarModel

extension AppStore {
    /// How long a step of quitting that only stops work in the app may take.
    package static let quitStopLimit = Duration.seconds(2)
    /// How long a step of quitting that waits for a write or a machine may take.
    package static let quitWaitLimit = Duration.seconds(10)

    /// The store's part of the app's quit, in the order it stops; the app's ``ServiceGroup`` takes it whole.
    package var quitServices: [ServiceGroup.Entry] {
        let wait = Self.quitWaitLimit
        return [
            ServiceGroup.Entry("background work", within: Self.quitStopLimit) { await self.stopBackgroundWork() },
            ServiceGroup.Entry("the saved state", within: wait) { await self.save() },
            ServiceGroup.Entry("the servers' place caches", within: wait) { await self.keepPlaceCaches() },
            ServiceGroup.Entry("the servers' shells", within: wait) { await self.endServerShells() },
            ServiceGroup.Entry("the purges of removed places", within: wait) { await self.purgeRemovedPlaces() },
            ServiceGroup.Entry("this Mac's preferences", within: wait) { await self.services.preferences?.flush() },
            // Before the servers' clients stop: a change of a server's place waits a moment to go there.
            ServiceGroup.Entry("the servers' preferences", within: wait) { await self.flushServerPreferences() },
            ServiceGroup.Entry("the review notes", within: wait) { await self.reviews?.saveNotes() },
            ServiceGroup.Entry("the backlogs", within: wait) { await self.saveBacklogs() },
            ServiceGroup.Entry("the session index", within: wait) { await self.services.sessions.saveIndex() },
            ServiceGroup.Entry("the Inbox's writes", within: wait) { await self.inbox.writesEnded() },
            ServiceGroup.Entry("Ask's writes", within: wait) { await self.askWritesEnded() },
            ServiceGroup.Entry("the machines", within: wait, machines),
        ]
    }

    /// Stops background work and lands what the store still writes, as the app's quit does, without the app's own
    /// services.
    package func shutdown() async {
        await ServiceGroup(quitServices).stop()
    }

    /// Waits until the changes of Ask's conversations made so far are kept on their hosts.
    private func askWritesEnded() async {
        for store in allStores + placeStores { await store.askStore?.kept() }
    }
}
