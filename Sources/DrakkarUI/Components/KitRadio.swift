import DrakkarCore
import SwiftUI

struct KitRadio: View {
    enum Look {
        case dot
        case thickRing
    }

    let isOn: Bool
    var look = Look.dot

    var body: some View {
        ZStack {
            Circle().strokeBorder(
                (isOn ? Theme.Color.accent : Theme.Color.borderControl).color,
                lineWidth: isOn && look == .thickRing ? RadioMetrics.thickRing : Metrics.borderWidth
            )
            if isOn, look == .dot {
                Circle().fill(Theme.Color.accent.color).frame(width: RadioMetrics.dot, height: RadioMetrics.dot)
            }
        }
        .frame(width: RadioMetrics.size, height: RadioMetrics.size)
    }
}
