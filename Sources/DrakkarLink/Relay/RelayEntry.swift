struct RelayEntry: Sendable {
    static let limit: Duration = .seconds(15)

    enum Step: Sendable, Hashable {
        case say(String)
        case entered(RelayWelcome)
        case closed(PairClosure)
        case nothing
    }

    private enum Stage {
        case waitsForChallenge, waitsForWelcome, isOver
    }

    private let address: String
    private let room: RoomNumber
    private let entrant: RelayEntrant
    private let build: String?
    private let identity: LinkIdentity
    private let cryptography: any LinkCryptography
    private var stage = Stage.waitsForChallenge
    let deadline: Duration

    init(
        address: String,
        room: RoomNumber,
        entrant: RelayEntrant,
        build: String? = nil,
        identity: LinkIdentity,
        cryptography: any LinkCryptography,
        at now: Duration
    ) {
        self.address = address
        self.room = room
        self.entrant = entrant
        self.build = build
        self.identity = identity
        self.cryptography = cryptography
        deadline = now + Self.limit
    }

    mutating func receive(_ text: String) throws(RelayEnd) -> Step {
        guard let reply = try? RelayReply(text) else { throw .violation }
        switch (reply, stage) {
        case (.challenge(let challenge), .waitsForChallenge):
            let statement = SignedStatement.auth(
                address: address,
                room: room,
                role: entrant.role,
                challenge: challenge,
                cryptography: cryptography
            )
            guard let signature = try? cryptography.sign(statement, with: identity.relay) else { throw .violation }
            stage = .waitsForWelcome
            let auth = RelayAuth(entrant, build: build, key: identity.publicKeys.relay, signature: signature)
            return .say(RelayText.of(auth))
        case (.welcome(let welcome), .waitsForWelcome) where welcome.limits.areUsable:
            stage = .isOver
            return .entered(welcome)
        case (.closed(let closure), .waitsForWelcome):
            return .closed(closure)
        case (.other, _):
            return .nothing
        default:
            // A second challenge too: one connection gives one signature.
            throw .violation
        }
    }
}
