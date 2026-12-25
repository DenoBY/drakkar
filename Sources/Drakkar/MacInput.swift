import CoreGraphics

nonisolated enum MacInput {
    private static let kCGAnyInputEventType: UInt32 = ~0

    static let sinceLast: @Sendable () -> Duration = {
        guard let anyInput = CGEventType(rawValue: kCGAnyInputEventType) else { return .zero }
        return .seconds(CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput))
    }
}
