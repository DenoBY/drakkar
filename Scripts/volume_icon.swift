import AppKit

// Read at build time: Apple's drawing is not ours to keep in the repository.
let diskPath = "/System/Library/Extensions/IOStorageFamily.kext/Contents/Resources/Removable.icns"

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("volume_icon: \(message)\n".utf8))
    exit(1)
}

guard CommandLine.arguments.count == 3 else { fail("usage: volume_icon.swift <logo.svg> <folder.iconset>") }
let logoPath = CommandLine.arguments[1]
let iconset = URL(fileURLWithPath: CommandLine.arguments[2])
guard let disk = NSImage(contentsOfFile: diskPath) else { fail("no system disk icon at \(diskPath)") }
guard let logo = NSImage(contentsOfFile: logoPath) else { fail("cannot read \(logoPath)") }

let logoShare = 450.0 / 1024
let diskFaceCenterFromTop = 458.0 / 1024

func icon(points: Int, scale: Int) -> Data? {
    let pixels = points * scale
    let base = disk.representations.first { $0.pixelsWide == pixels && Int($0.size.width) == points }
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
    guard let base, let bitmap = blank?.retagging(with: .sRGB), let context = NSGraphicsContext(bitmapImageRep: bitmap)
    else { return nil }
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    let whole = Double(pixels)
    base.draw(in: NSRect(x: 0, y: 0, width: whole, height: whole))
    let side = (logoShare * whole).rounded()
    let left = ((whole - side) / 2).rounded()
    let bottom = (whole * (1 - diskFaceCenterFromTop) - side / 2).rounded()
    logo.draw(in: NSRect(x: left, y: bottom, width: side, height: side))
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
