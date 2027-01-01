import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

protocol WindowAsksEngine: AreaEngine {
    var windowAsks: EngineWindowAsks { get }
    var windowClient: String? { get }

    func publish(_ body: HostEventBody, key: String)
}

extension HostEngine: WindowAsksEngine {
    var windowAsks: EngineWindowAsks { awayFromTabs.windowAsks }

    func windowAnswered(_ answer: WindowAnswer, by origin: String) {
        windowAsks.windowAnswered(answer, by: origin)
    }
}

enum WindowWord: Sendable {
    case told(WindowAnswer.Outcome)
    case silent
    case nobody
}

final class EngineWindowAsks {
    private struct Asked {
        let client: String
        let told: CheckedContinuation<WindowWord, Never>
    }

    private static let limit = Duration.seconds(120)

    private var asked: [UUID: Asked] = [:]

    func ask(_ ask: WindowAsk, on engine: isolated some WindowAsksEngine) async -> WindowWord {
        guard let client = engine.windowClient else { return .nobody }
        return await withCheckedContinuation { (told: CheckedContinuation<WindowWord, Never>) in
            asked[ask.id] = Asked(client: client, told: told)
            engine.publish(.windowApply(WindowApply(apply: ask, client: client)), key: ask.id.uuidString)
            engine.background.follow { [weak engine] in
                guard (try? await Task.sleep(for: Self.limit)) != nil else { return }
                await engine?.isolated { $0.windowAsks.end(ask.id, with: .silent) }
            }
        }
    }

    func act(onSetup act: WindowAsk.ActOnSetup, on engine: isolated some WindowAsksEngine) async throws(HostError) {
        switch await ask(.actOnSetup(act), on: engine) {
        case .told(.setupActedOn(true)): return
        case .told: throw .refused(.setupMovedOn)
        case .silent, .nobody: throw .refused(.windowGone)
        }
    }

    func windowAnswered(_ answer: WindowAnswer, by origin: String) {
        guard asked[answer.id]?.client == origin else { return }
        end(answer.id, with: .told(answer.outcome))
    }

    func clientGone(_ origin: String) {
        for (id, ask) in asked where ask.client == origin { end(id, with: .silent) }
    }

    private func end(_ id: UUID, with word: WindowWord) {
        asked.removeValue(forKey: id)?.told.resume(returning: word)
    }
}
