import AppKit
import DrakkarCore
import SwiftUI

struct QRCode: Equatable {
    let side: Int
    private let dark: [Bool]

    init?(_ text: String) {
        // Q: a quarter of the code may be covered, and the mark covers less than a tenth.
        let parameters: [String: Any] = ["inputMessage": Data(text.utf8), "inputCorrectionLevel": "Q"]
        guard let image = CIFilter(name: "CIQRCodeGenerator", parameters: parameters)?.outputImage,
            let picture = CIContext().createCGImage(image, from: image.extent)
        else { return nil }
        let (width, height) = (picture.width, picture.height)
        var pixels = [UInt8](repeating: .max, count: width * height)
        let isDrawn = pixels.withUnsafeMutableBytes { buffer in
            guard
                let context = CGContext(
                    data: buffer.baseAddress,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: width,
                    space: CGColorSpaceCreateDeviceGray(),
                    bitmapInfo: CGImageAlphaInfo.none.rawValue
                )
            else { return false }
            context.draw(picture, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        // The filter leaves a light border of its own around the code.
        guard isDrawn, let first = pixels.firstIndex(where: { $0 < 128 }) else { return nil }
        let border = first / width
        let side = width - 2 * border
        self.side = side
        dark = (0..<side * side).map { pixels[(border + $0 / side) * width + border + $0 % side] < 128 }
    }

    func isDark(_ column: Int, _ row: Int) -> Bool { dark[row * side + column] }
}

struct QRCodeView: View {
    enum Look {
        case live
        case faded
    }

    /// The light border a reader needs, in squares of the code.
    private static let border = 4
    private static let markRoom = CGSize(width: 0.31, height: 0.24)
    private static let markSide = CGSize(width: 0.24, height: 0.17)

    let code: QRCode?
    var look = Look.live

    init(text: String, look: Look = .live) {
        code = QRCode(text)
        self.look = look
    }

    private var light: Color { (look == .live ? Theme.Color.textPrimary : Theme.Color.fillDisabled).color }
    private var dark: RGBA { look == .live ? Theme.Color.backdrop : Theme.Color.surfaceChrome }

    var body: some View {
        RoundedRectangle(cornerRadius: DesignTokens.Radius.md)
            .fill(light)
            .overlay {
                if let code {
                    GeometryReader { geometry in
                        let unit = geometry.size.width / CGFloat(code.side + 2 * Self.border)
                        squares(of: code, unit: unit)
                        if look == .live {
                            let side = unit * CGFloat(code.side)
                            DrakkarMark(tint: dark)
                                .frame(width: side * Self.markSide.width, height: side * Self.markSide.height)
                                .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
                        }
                    }
                }
            }
    }

    private func squares(of code: QRCode, unit: CGFloat) -> some View {
        let middle = CGFloat(code.side) / 2
        let room = CGSize(
            width: CGFloat(code.side) * Self.markRoom.width / 2,
            height: CGFloat(code.side) * Self.markRoom.height / 2
        )
        return Canvas { context, _ in
            context.withCGContext { context in
                // Neighbours meet without a light seam between them.
                context.setShouldAntialias(false)
                context.setFillColor(dark.nsColor.cgColor)
                for row in 0..<code.side {
                    for column in 0..<code.side where code.isDark(column, row) {
                        let (x, y) = (CGFloat(column), CGFloat(row))
                        if abs(x + 0.5 - middle) < room.width, abs(y + 0.5 - middle) < room.height { continue }
                        let border = CGFloat(Self.border)
                        context.fill(CGRect(x: (x + border) * unit, y: (y + border) * unit, width: unit, height: unit))
                    }
                }
            }
        }
    }
}

private struct DrakkarMark: NSViewRepresentable {
    var tint: RGBA

    func makeNSView(context: Context) -> MarkView {
        let view = MarkView()
        view.promptTint = tint
        return view
    }

    func updateNSView(_ view: MarkView, context: Context) {
        view.promptTint = tint
    }
}
