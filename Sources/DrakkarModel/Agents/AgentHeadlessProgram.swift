package struct AgentHeadlessProgram: Sendable {
    package let name: String
    package let productName: String
    /// The first version that keeps the agent in the folders of a run.
    package let minimumVersion: String
    package let version: @Sendable (_ output: String) -> String?

    package init(
        name: String,
        productName: String,
        minimumVersion: String,
        version: @escaping @Sendable (_ output: String) -> String?
    ) {
        self.name = name
        self.productName = productName
        self.minimumVersion = minimumVersion
        self.version = version
    }

    package func search(path: String?, isExecutable: (String) -> Bool) -> String? {
        for folder in (path ?? "").split(separator: ":") {
            let candidate = PathText.appending(name, to: String(folder))
            if isExecutable(candidate) { return candidate }
        }
        return nil
    }

    package func notFound(configuredPath: String?) -> AgentHeadlessRefusal {
        let problem = configuredPath.map { "\($0) is not a program" } ?? "\(name) was not found"
        return AgentHeadlessRefusal(
            cause: .programNotFound,
            description: "\(productName) can't start: \(problem). Check Settings or install it."
        )
    }

    package func check(version: String?, purpose: String) throws(AgentHeadlessRefusal) {
        guard let version else {
            throw AgentHeadlessRefusal(
                cause: .versionUnknown,
                description: "\(productName) did not tell its version, and \(purpose) need "
                    + "\(minimumVersion) or newer. Check that \(name) --version works."
            )
        }
        guard !version.numericallyPrecedes(minimumVersion) else {
            throw AgentHeadlessRefusal(
                cause: .versionTooOld,
                description: "\(productName) \(version) is too old: \(purpose) need \(minimumVersion) or newer. "
                    + "Update it and run again."
            )
        }
    }
}
