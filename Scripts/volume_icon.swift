import AppKit

// Read at build time: Apple's drawing is not ours to keep in the repository.
let diskPath = "/System/Library/Extensions/IOStorageFamily.kext/Contents/Resources/Removable.icns"

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("volume_icon: \(message)\n".utf8))
    exit(1)
}

guard CommandLine.arguments.count == 3 else { fail("usage: volume_icon.swift <mark.svg> <folder.iconset>") }
let markPath = CommandLine.arguments[1]
let iconset = URL(fileURLWithPath: CommandLine.arguments[2])
guard let disk = NSImage(contentsOfFile: diskPath) else { fail("no system disk icon at \(diskPath)") }
guard let mark = NSImage(contentsOfFile: markPath), mark.size.width > 0 else { fail("cannot read \(markPath)") }

let markWidthShare = 470.0 / 1024
let markCenterFromTopShare = 458.0 / 1024
let arrowAreaShare = (left: 277.0 / 1024, right: 747.0 / 1024, top: 225.0 / 1024, bottom: 700.0 / 1024)
let faceShading = 30.0
let visibleDifference = 12.0

typealias Color = SIMD3<Double>

func brightness(_ color: Color) -> Double { color.sum() / 3 }

struct FacePixels {
    let bytes: UnsafeMutablePointer<UInt8>
    let bytesPerRow: Int

    func color(_ x: Int, _ y: Int) -> Color {
        let pixel = bytes + y * bytesPerRow + x * 4
        return Color(Double(pixel[0]), Double(pixel[1]), Double(pixel[2]))
    }

    func isOpaque(_ x: Int, _ y: Int) -> Bool { bytes[y * bytesPerRow + x * 4 + 3] == 255 }

    func set(_ color: Color, _ x: Int, _ y: Int) {
        let pixel = bytes + y * bytesPerRow + x * 4
        for channel in 0..<3 { pixel[channel] = UInt8(min(max(color[channel].rounded(), 0), 255)) }
    }
}

func smoothed(_ line: [Color], radius: Int) -> [Color] {
    line.indices.map { index in
        let reach = min(radius, index, line.count - 1 - index)
        let window = line[(index - reach)...(index + reach)]
        return window.reduce(Color.zero, +) / Double(window.count)
    }
}

func eraseArrow(_ face: FacePixels, pixels: Int) {
    let whole = Double(pixels)
    let left = Int((arrowAreaShare.left * whole).rounded(.down))
    let right = Int((arrowAreaShare.right * whole).rounded(.up))
    let top = Int((arrowAreaShare.top * whole).rounded(.down))
    let bottom = Int((arrowAreaShare.bottom * whole).rounded(.up))

    let edge =
        (left...right).flatMap { [($0, top), ($0, bottom)] } + (top...bottom).flatMap { [(left, $0), (right, $0)] }
    let edgeBrightness = edge.map { brightness(face.color($0.0, $0.1)) }
    guard edge.allSatisfy({ face.isOpaque($0.0, $0.1) }),
        edgeBrightness.max()! - edgeBrightness.min()! <= faceShading
    else {
        fail("the \(pixels) px disk in \(diskPath) has no plain face where the mark goes: this macOS draws it anew")
    }

    let radius = pixels / 40
    let topLine = smoothed((left...right).map { face.color($0, top) }, radius: radius)
    let bottomLine = smoothed((left...right).map { face.color($0, bottom) }, radius: radius)
    let leftLine = smoothed((top...bottom).map { face.color(left, $0) }, radius: radius)
    let rightLine = smoothed((top...bottom).map { face.color(right, $0) }, radius: radius)

    func plainFace(_ x: Int, _ y: Int) -> Color {
        let across = Double(x - left) / Double(right - left)
        let down = Double(y - top) / Double(bottom - top)
        let sides = leftLine[y - top] * (1 - across) + rightLine[y - top] * across
        let ends = topLine[x - left] * (1 - down) + bottomLine[x - left] * down
        let upperCorners = topLine.first! * (1 - across) + topLine.last! * across
        let lowerCorners = bottomLine.first! * (1 - across) + bottomLine.last! * across
        return sides + ends - upperCorners * (1 - down) - lowerCorners * down
    }

    let area = (top + 1..<bottom).flatMap { y in (left + 1..<right).map { x in (x, y, plainFace(x, y)) } }
    let hasArrow = area.contains { x, y, plain in
        abs(brightness(face.color(x, y)) - brightness(plain)) > visibleDifference
    }
    guard hasArrow else { return }
    for (x, y, plain) in area { face.set(plain, x, y) }
}

func icon(points: Int, scale: Int) -> Data? {
    let pixels = points * scale
    let sharp = disk.representations.filter { $0.pixelsWide >= pixels && $0.pixelsWide == $0.pixelsHigh }
    let base = sharp.min {
        ($0.pixelsWide, abs($0.size.width - Double(points))) < ($1.pixelsWide, abs($1.size.width - Double(points)))
    }
    let blank = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixels,
        pixelsHigh: pixels,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )
    guard let base, let bitmap = blank?.retagging(with: .sRGB), let bytes = bitmap.bitmapData,
        let context = NSGraphicsContext(bitmapImageRep: bitmap)
    else { return nil }
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    let whole = Double(pixels)
    base.draw(in: NSRect(x: 0, y: 0, width: whole, height: whole))
    context.flushGraphics()
    eraseArrow(FacePixels(bytes: bytes, bytesPerRow: bitmap.bytesPerRow), pixels: pixels)

    let width = (markWidthShare * whole).rounded()
    let height = (width * mark.size.height / mark.size.width).rounded()
    let left = ((whole - width) / 2).rounded()
    let bottom = (whole * (1 - markCenterFromTopShare) - height / 2).rounded()
    mark.draw(in: NSRect(x: left, y: bottom, width: width, height: height))
    context.flushGraphics()
    return bitmap.representation(using: .png, properties: [:])
}

do {
    try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
    for points in [16, 32, 128, 256, 512] {
        for scale in [1, 2] {
            guard let png = icon(points: points, scale: scale) else {
                fail("\(diskPath) holds no usable \(points)x\(points)@\(scale)x")
            }
            let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
            try png.write(to: iconset.appendingPathComponent(name))
        }
    }
} catch {
    fail("\(error.localizedDescription)")
}
