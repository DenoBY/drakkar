import DrakkarModel

extension DeleteConsent {
    package init(_ facts: DeleteFacts) {
        self.init(
            of: facts.snapshot,
            defaultChoice: facts.defaultChoice,
            losesUnlistedWork: !facts.lostAgentFiles.isEmpty || !facts.unsavedFiles.isEmpty
        )
    }

    package init(_ facts: GroupDeleteFacts) {
        self.init(of: facts.read, defaultChoice: facts.defaultChoice)
    }
}
