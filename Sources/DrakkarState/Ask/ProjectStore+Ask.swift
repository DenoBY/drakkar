extension ProjectStore {
    /// The conversations about the code of the place's copies, made on first use.
    package var ask: AskStore {
        if let askStore { return askStore }
        let store = AskStore(project: self)
        askStore = store
        return store
    }
}
