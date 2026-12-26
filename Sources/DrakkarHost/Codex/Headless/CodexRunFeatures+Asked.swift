import DrakkarModel

extension CodexRunFeatures {
    static func turnedOff(by codex: CodexProgram, processes: any ProcessRunner) async throws(AgentHeadlessRefusal)
        -> [String]
    {
        do throws(CodexQuestionError) {
            return turnedOff(of: try await codex.answer(toAllPages: CodexQuestion.features(after:), with: processes))
        } catch {
            throw AgentHeadlessRefusal(
                cause: .filesNotWritten,
                description: "Codex did not tell which of its features are on, so Drakkar can't turn off those a run "
                    + "without a terminal must not have. \(ErrorText.of(error))"
            )
        }
    }
}
