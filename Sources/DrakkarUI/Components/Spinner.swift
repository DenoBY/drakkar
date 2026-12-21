import DrakkarCore
import SwiftUI

struct Spinner: View {
    @State private var turning = false

    var body: some View {
        ZStack {
            Circle().strokeBorder(Theme.Color.borderControl.color, lineWidth: MachineMetrics.spinnerLine)
            Circle()
                .trim(from: 0, to: 0.25)
                .stroke(
                    Theme.Color.statusWorking.color,
                    style: StrokeStyle(lineWidth: MachineMetrics.spinnerLine, lineCap: .round)
                )
                .padding(MachineMetrics.spinnerLine / 2)
                .rotationEffect(.degrees(turning ? 360 : 0))
                // Only the turn animates: a transaction around the start would also move the ring with its line's
                // layout, off the middle of the text.
                .animation(.linear(duration: 1).repeatForever(autoreverses: false), value: turning)
        }
        .frame(width: MachineMetrics.spinner, height: MachineMetrics.spinner)
        .onAppear { turning = true }
    }
}
