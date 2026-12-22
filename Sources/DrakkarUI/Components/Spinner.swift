import DrakkarCore
import SwiftUI

struct Spinner: View {
    @State private var turning = false

    var body: some View {
        ZStack {
            Circle().strokeBorder(Theme.Color.borderControl.color, lineWidth: SpinnerMetrics.line)
            Circle()
                .trim(from: 0, to: 0.25)
                .stroke(
                    Theme.Color.statusWorking.color,
                    style: StrokeStyle(lineWidth: SpinnerMetrics.line, lineCap: .round)
                )
                .padding(SpinnerMetrics.line / 2)
                .rotationEffect(.degrees(turning ? 360 : 0))
                // Only the turn animates: a transaction around the start would also move the ring with its line's
                // layout, off the middle of the text.
                .animation(
                    .linear(duration: SpinnerMetrics.secondsPerTurn).repeatForever(autoreverses: false),
                    value: turning
                )
        }
        .frame(width: SpinnerMetrics.diameter, height: SpinnerMetrics.diameter)
        .onAppear { turning = true }
    }
}
