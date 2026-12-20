import DrakkarModel

extension AppStore {
    /// The store's part of the app's quit, in the order it stops; the app's ``ServiceGroup`` takes it whole.
    package var quitServices: [ServiceGroup.Entry] {
        let stop = ServiceGroup.Wait.ownWork
        let machineStop = ServiceGroup.Wait.processes
        return [
            ServiceGroup.Entry("background work", waits: stop) { await self.stopBackgroundWork() },
            ServiceGroup.Entry("the saved state", waits: .toEnd) { await self.stateKeeper.save() },
            ServiceGroup.Entry("the servers' shells", waits: machineStop) { await self.serverAgents.endServerShells() },
            ServiceGroup.Entry("the purges of removed places", waits: machineStop) {
                await self.placeRemovals.purgeRemovedPlaces()
            },
            ServiceGroup.Entry("this Mac's preferences", waits: .toEnd) { await self.services.preferences?.flush() },
            // Before the servers' clients stop: a change of a server's place waits a moment to go there.
            ServiceGroup.Entry("the servers' preferences", waits: .toEnd) {
                await self.preferences.flushServerPreferences()
            },
            ServiceGroup.Entry("the review notes", waits: .toEnd) { await self.reviews?.saveNotes() },
            ServiceGroup.Entry("the servers' review notes", waits: .toEnd) {
                await self.serverPlaces.flushServerNotes()
            },
            // After the servers' notes: what a server did not take of them waits in its cache.
            ServiceGroup.Entry("the servers' place caches", waits: .toEnd) {
                await self.serverPlaces.keepPlaceCaches()
            },
            ServiceGroup.Entry("the backlogs", waits: .toEnd) { await self.backlogs.save() },
            ServiceGroup.Entry("the session index", waits: .toEnd) { await self.services.sessions.saveIndex() },
            ServiceGroup.Entry("the Inbox's writes", waits: .toEnd) { await self.inbox.writesEnded() },
            ServiceGroup.Entry("Ask's writes", waits: .toEnd) { await self.askWritesEnded() },
            ServiceGroup.Entry("the machines", waits: machineStop, machines),
        ]
    }

    /// Stops background work and lands what the store still writes, as the app's quit does, without the app's own
    /// services.
    package func shutdown() async {
        await ServiceGroup(quitServices).stop()
    }

    /// Waits until the changes of Ask's conversations made so far are kept on their hosts.
    private func askWritesEnded() async {
        for store in appWindows.allStores + placeStores { await store.askStore?.kept() }
    }
}
