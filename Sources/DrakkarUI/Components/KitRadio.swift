import DrakkarCore
import SwiftUI

struct KitRadio: View {
    let isOn: Bool

    var body: some View {
        ZStack {
            Circle().strokeBorder(
                (isOn ? Theme.Color.accent : Theme.Color.borderControl).color,
                lineWidth: Metrics.borderWidth
            )
            if isOn {
                Circle().fill(Theme.Color.accent.color).frame(width: RadioMetrics.dot, height: RadioMetrics.dot)
            }
        }
        .frame(width: RadioMetrics.size, height: RadioMetrics.size)
    }
}
