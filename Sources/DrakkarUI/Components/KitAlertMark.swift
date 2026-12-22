import DrakkarCore
import SwiftUI

struct KitAlertMark: View {
    @Environment(\.settingsFonts) private var fonts

    var body: some View {
        Text("!").font(fonts.font(DesignTokens.Text.rowBold)).foregroundStyle(Theme.Color.statusWaiting.color)
    }
}
