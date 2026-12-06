import AVFoundation
import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins

// usage: polish <promo|readme|full> <film.mp4> <timeline.json> <out.mp4> <sheet.png> [bitrate]
// promo: the whole film, then the end card; readme: the timeline's README cut, crossfaded, no card; full: the film alone.
// Turns a window film and its timeline into a Screen-Studio-like video: the window filling the whole 16:10 frame;
// eased zoom and pan to each beat's focus; a synthetic pointer gliding to each click; captions and keycaps.

struct Timeline: Decodable {
    struct Beat: Decodable {
        let name: String
        let caption: String
        /// The shortcut of the beat's action, shown in the caption as a key cap.
        let keys: String?
        /// How far above its usual place the caption stands, in the HUD's points: clear of a bar of buttons it would
        /// cover.
        let lift: Double?
        let start: Double
        let end: Double
    }
    struct Click: Decodable {
        let time: Double
        let point: [Double]
        /// When the wave stops short: what was clicked went away and the wave would sit on what took its place.
        let ends: Double?
    }
    struct Key: Decodable {
        let time: Double
        let key: String
    }
    struct Shot: Decodable {
        let time: Double
        let focus: [Double]?
    }
    let width: Int
    let height: Int
    let duration: Double
    let beats: [Beat]
    let clicks: [Click]
    let moves: [Click]?
    let keys: [Key]
    let cameras: [Shot]?
    /// The README's cut: [start, end] of each part it keeps.
    let readme: [[Double]]?
    /// Stretches of the film shown as their last frame instead: a flash of what should not be seen.
    let holds: [[Double]]?
    /// [time, seconds]: the picture stops at `time` for `seconds`, everything after it comes that much later.
    let pauses: [[Double]]?
}

/// The film's own time for output time `t`: inside a hold, the frame right after it.
func sourceTime(_ t: Double) -> Double {
    (timeline.holds ?? []).first { t >= $0[0] && t < $0[1] }?[1] ?? t
}

_ = NSApplication.shared
let args = CommandLine.arguments
let mode = args[1]
let filmURL = URL(fileURLWithPath: args[2])
let timeline = try! JSONDecoder().decode(Timeline.self, from: Data(contentsOf: URL(fileURLWithPath: args[3])))
let outURL = URL(fileURLWithPath: args[4])
let sheetURL = URL(fileURLWithPath: args[5])
let bitrate = args.count > 6 ? Int(args[6])! : 2_800_000

// MARK: - Layout

let W: CGFloat = 1920
let H: CGFloat = 1200
let fps: Double = 30
/// Negative: the capture's 1 px window outline and the dark rim of its round corners fall outside the frame.
let margin: CGFloat = -4
let FW = CGFloat(timeline.width)
let FH = CGFloat(timeline.height)
let base = min((W - 2 * margin) / FW, (H - 2 * margin) / FH)
let originX = (W - FW * base) / 2
let originY = (H - FH * base) / 2
/// The captions, keycaps and click waves were sized for the window drawn 0.56 times its pixels; they grow with it.
let hud = base / 0.56
let maxZoom: CGFloat = 1.5
/// Off: only the clicks' waves show where the user acts.
let drawsPointer = true

struct Camera {
    var cx: CGFloat  // film px, from the top left
    var cy: CGFloat
    var z: CGFloat
}

/// Where the film point (top-left px) lands in the stage (output coordinates at zoom 1, bottom-left origin).
func stage(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
    CGPoint(x: originX + x * base, y: originY + (FH - y) * base)
}

func clamped(_ camera: Camera) -> Camera {
    var c = camera
    c.z = max(1, min(maxZoom, c.z))
    let s = stage(c.cx, c.cy)
    let halfW = W / (2 * c.z)
    let halfH = H / (2 * c.z)
    let sx = min(max(s.x, halfW), W - halfW)
    let sy = min(max(s.y, halfH), H - halfH)
    c.cx = (sx - originX) / base
    c.cy = FH - (sy - originY) / base
    return c
}

let full = Camera(cx: FW / 2, cy: FH / 2, z: 1)

func camera(for rect: CGRect?, pad: CGFloat = 70) -> Camera {
    guard let rect else { return full }
    let w = rect.width + 2 * pad
    let h = rect.height + 2 * pad
    let z = min(W / (base * w), H / (base * h))
    return clamped(Camera(cx: rect.midX, cy: rect.midY, z: z))
}

/// The film rect (top-left px) a camera shows.
func visible(_ c: Camera) -> CGRect {
    let w = W / (base * c.z)
    let h = H / (base * c.z)
    return CGRect(x: c.cx - w / 2, y: c.cy - h / 2, width: w, height: h)
}

func rect(_ a: [Double]?) -> CGRect? {
    guard let a, a.count == 4 else { return nil }
    return CGRect(x: a[0], y: a[1], width: a[2], height: a[3])
}

// MARK: - Pointer path

/// A glide of the pointer to a click or, slower, to where the action is: eased, on a slight arc.
struct Glide {
    var start: Double
    var end: Double
    var from: CGPoint
    var to: CGPoint
    var bend: CGFloat
}

/// A wait right before each click: the hand settles on the control.
let settle = 0.2
var glides: [Glide] = []
var pointerAt = CGPoint(x: FW * 0.64, y: FH * 0.74)
let pointerStart = pointerAt
var lastTime = 0.2
let clickTimes = timeline.clicks.map(\.time)
// A drift too close to the next click would make the hand late for it: left out.
let drifts = (timeline.moves ?? []).filter { move in
    !clickTimes.contains { $0 > move.time && $0 - move.time < 1.0 }
}
let targets = (timeline.clicks.map { ($0, true) } + drifts.map { ($0, false) })
    .sorted { $0.0.time < $1.0.time }
/// The shortest glide to a click after a drift, with the rest between them.
let clickApproach = 0.9
for (index, (event, isClick)) in targets.enumerated() {
    let to = CGPoint(x: event.point[0], y: event.point[1])
    let distance = Double(hypot(to.x - pointerAt.x, to.y - pointerAt.y))
    let duration = isClick ? min(1.05, 0.55 + distance / 3800) : min(1.7, 0.9 + distance / 3000)
    let earliest = lastTime + (index == 0 ? 0 : 0.3)
    // The hand stays on a click until the screen has answered it; a drift that would leave sooner waits.
    var end = isClick ? event.time - settle : max(event.time, earliest + duration)
    // A drift ends in time for the hand to reach the next click and settle on it; with no room, it is left out.
    if !isClick, let next = clickTimes.first(where: { $0 > event.time }) {
        end = min(end, next - settle - clickApproach)
        if end - earliest < 0.5 { continue }
    }
    let start = min(max(earliest, end - duration), end - 0.3)
    let side: CGFloat = index % 2 == 0 ? 1 : -1
    glides.append(Glide(start: start, end: end, from: pointerAt, to: to, bend: 0.11 * side))
    pointerAt = to
    lastTime = end + (isClick ? settle : 0)
}

func smooth(_ u: Double) -> Double {
    let x = min(1, max(0, u))
    return x * x * (3 - 2 * x)
}

/// A hand at rest is never quite still: a few pixels of slow drift, none while it glides or settles on a click.
func sway(_ t: Double) -> CGPoint {
    var weight = 1.0
    for glide in glides where t > glide.start - 0.3 && t < glide.end + 0.6 {
        let into = t < glide.start ? (glide.start - t) / 0.3 : 0
        let out = t > glide.end ? (t - glide.end) / 0.6 : 0
        weight = min(weight, smooth(max(into, out)))
    }
    for click in clickTimes where t > click - 0.6 && t < click + 0.5 {
        weight = min(weight, smooth(abs(t < click ? click - t : (t - click)) / 0.5) * (t < click ? 0 : 1))
    }
    let x = sin(t * 0.83) * 5 + sin(t * 2.1 + 1.3) * 2
    let y = cos(t * 0.67 + 0.4) * 4 + sin(t * 1.7) * 2
    return CGPoint(x: x * weight, y: y * weight)
}

func pointerPosition(_ t: Double) -> CGPoint {
    var at = pointerStart
    let drift = sway(t)
    for glide in glides {
        if t < glide.start { break }
        if t >= glide.end { at = glide.to; continue }
        let u = (t - glide.start) / (glide.end - glide.start)
        let e = CGFloat(easeInOut(u))
        let mid = CGPoint(x: (glide.from.x + glide.to.x) / 2, y: (glide.from.y + glide.to.y) / 2)
        let dx = glide.to.x - glide.from.x
        let dy = glide.to.y - glide.from.y
        let bend = CGPoint(x: mid.x - dy * glide.bend, y: mid.y + dx * glide.bend)
        let a = (1 - e) * (1 - e)
        let b = 2 * (1 - e) * e
        let c = e * e
        at = CGPoint(
            x: a * glide.from.x + b * bend.x + c * glide.to.x,
            y: a * glide.from.y + b * bend.y + c * glide.to.y
        )
        break
    }
    return CGPoint(x: at.x + drift.x, y: at.y + drift.y)
}

// MARK: - Camera keyframes

func easeInOut(_ u: Double) -> Double {
    u < 0.5 ? 4 * u * u * u : 1 - pow(-2 * u + 2, 3) / 2
}

/// A camera move: from where the camera is at `start` to `target`, eased over `duration`.
struct Move {
    var start: Double
    var duration: Double
    var target: Camera
    var from: Camera = full
}

func same(_ a: Camera, _ b: Camera) -> Bool {
    abs(a.z - b.z) < 0.02 && hypot(a.cx - b.cx, a.cy - b.cy) < 4
}

func blend(_ a: Camera, _ b: Camera, _ e: CGFloat) -> Camera {
    let z = exp(log(a.z) + (log(b.z) - log(a.z)) * e)
    return clamped(Camera(cx: a.cx + (b.cx - a.cx) * e, cy: a.cy + (b.cy - a.cy) * e, z: max(1, z)))
}

/// The camera for a focus: zoomed so the focus fits, at most `maxZoom`; a zoom too small to tell is no zoom.
func cameraFor(_ focus: CGRect?) -> Camera {
    guard let focus else { return full }
    // Room below for the caption, which would cover the focus's last lines.
    let fit = camera(for: CGRect(x: focus.minX, y: focus.minY, width: focus.width, height: focus.height + 110), pad: 24)
    return fit.z < 1.12 ? full : fit
}

var moves: [Move] = []

/// Where the moves so far have the camera at `t`.
func cameraSoFar(_ t: Double) -> Camera {
    guard let move = moves.last(where: { $0.start <= t }) else { return full }
    let u = min(1, (t - move.start) / move.duration)
    return u >= 1 ? move.target : blend(move.from, move.target, CGFloat(easeInOut(u)))
}

do {
    var target = full
    for shot in timeline.cameras ?? [] {
        let next = cameraFor(rect(shot.focus))
        if same(next, target) { continue }
        target = next
        var start = shot.time - 0.1
        // A click the camera does not show: the camera sets off with the pointer, to keep the hand in sight.
        if let glide = glides.first(where: { abs($0.end + 0.12 - shot.time) < 0.08 }),
            !visible(cameraSoFar(glide.start)).insetBy(dx: 40, dy: 40).contains(glide.to)
        {
            start = glide.start
        }
        start = max(start, (moves.last.map { $0.start + 0.3 } ?? 0))
        moves.append(Move(start: max(0, start), duration: 0.8, target: next, from: cameraSoFar(max(0, start))))
    }
}

func cameraAt(_ t: Double) -> Camera {
    guard let move = moves.last(where: { $0.start <= t }) else { return full }
    let u = min(1, (t - move.start) / move.duration)
    return u >= 1 ? move.target : blend(move.from, move.target, CGFloat(easeInOut(u)))
}

/// The film point (top-left px) in output coordinates (bottom-left) under camera `c`.
func output(_ x: CGFloat, _ y: CGFloat, _ c: Camera) -> CGPoint {
    let p = stage(x, y)
    let center = stage(c.cx, c.cy)
    return CGPoint(x: (p.x - center.x) * c.z + W / 2, y: (p.y - center.y) * c.z + H / 2)
}

// MARK: - Pictures

func bitmap(_ width: Int, _ height: Int, _ draw: (CGContext) -> Void) -> CGImage {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    let previous = NSGraphicsContext.current
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    draw(context)
    NSGraphicsContext.current = previous
    return context.makeImage()!
}

func rounded(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

/// White but for the capture's round corners (a little wider than them), where the window's bars show instead.
let squareCorners = CIImage(
    cgImage: bitmap(Int(FW), Int(FH)) { context in
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.addPath(rounded(CGRect(x: 0, y: 0, width: FW, height: FH), 36))
        context.fillPath()
    }
)

let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
        green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255,
        alpha: alpha
    )
}

func backdrop() -> CGImage {
    bitmap(Int(W), Int(H)) { context in
        let linear = CGGradient(
            colorsSpace: srgb,
            colors: [color(0x282B36), color(0x111318)] as CFArray,
            locations: [0, 1]
        )!
        context.drawLinearGradient(linear, start: CGPoint(x: 0, y: H), end: CGPoint(x: W, y: 0), options: [])
        let glow = CGGradient(
            colorsSpace: srgb,
            colors: [color(0xCC7832, 0.10), color(0xCC7832, 0)] as CFArray,
            locations: [0, 1]
        )!
        context.drawRadialGradient(
            glow,
            startCenter: CGPoint(x: W * 0.5, y: H * 1.05),
            startRadius: 0,
            endCenter: CGPoint(x: W * 0.5, y: H * 1.05),
            endRadius: W * 0.55,
            options: []
        )
    }
}
let background = CIImage(cgImage: backdrop())

// The pointer: macOS's own arrow, black with its white outline and shadow, at its size against the window's points.
let cursorImage: CIImage
let cursorHot: CGPoint
do {
    let arrow = NSCursor.arrow
    let points = arrow.image.size
    // The film is the window at twice its points, drawn `base` times its pixels.
    let pixelsPerPoint = 2 * base
    let supersample: CGFloat = 4
    let width = Int((points.width * pixelsPerPoint * supersample).rounded(.up))
    let height = Int((points.height * pixelsPerPoint * supersample).rounded(.up))
    let image = bitmap(width, height) { _ in
        arrow.image.draw(in: NSRect(x: 0, y: 0, width: width, height: height))
    }
    cursorImage = CIImage(cgImage: image).transformed(
        by: CGAffineTransform(scaleX: 1 / supersample, y: 1 / supersample)
    )
    cursorHot = CGPoint(x: arrow.hotSpot.x * pixelsPerPoint, y: (points.height - arrow.hotSpot.y) * pixelsPerPoint)
}

/// A caption or key cap: the shape's mask and its picture, drawn at the size they show.
struct Chip {
    let image: CIImage
    let shape: CIImage
    var size: CGSize { image.extent.size }
}

func chip(
    _ text: String,
    font: NSFont,
    padX: CGFloat,
    padY: CGFloat,
    minWidth: CGFloat = 0,
    radius: CGFloat? = nil,
    kern: CGFloat = 0
) -> Chip {
    let string = NSAttributedString(
        string: text,
        attributes: [.font: font, .foregroundColor: NSColor(cgColor: color(0xE8EAED))!, .kern: kern]
    )
    let size = string.size()
    let w = max(minWidth, (size.width + 2 * padX).rounded(.up))
    let h = (size.height + 2 * padY).rounded(.up)
    let r = radius ?? h / 2
    let box = CGRect(x: 0, y: 0, width: w, height: h)
    let image = bitmap(Int(w), Int(h)) { context in
        context.setFillColor(color(0x1E1F20, 0.5))
        context.addPath(rounded(box, r))
        context.fillPath()
        context.setStrokeColor(color(0xFFFFFF, 0.07))
        context.setLineWidth(1)
        context.addPath(rounded(box.insetBy(dx: 0.5, dy: 0.5), r - 0.5))
        context.strokePath()
        string.draw(at: NSPoint(x: (w - size.width) / 2, y: (h - size.height) / 2 - font.descender * 0.08))
    }
    let shape = bitmap(Int(w), Int(h)) { context in
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.addPath(rounded(box, r))
        context.fillPath()
    }
    return Chip(image: CIImage(cgImage: image), shape: CIImage(cgImage: shape))
}

func pill(_ text: String, keys: String? = nil) -> Chip {
    guard let keys, !keys.isEmpty else {
        return chip(
            text,
            font: NSFont.systemFont(ofSize: 22 * hud, weight: .medium),
            padX: 18 * hud,
            padY: 9 * hud,
            radius: 10 * hud
        )
    }
    // The caption, then its shortcut as a small key cap inside the same HUD.
    let font = NSFont.systemFont(ofSize: 22 * hud, weight: .medium)
    let string = NSAttributedString(
        string: text,
        attributes: [.font: font, .foregroundColor: NSColor(cgColor: color(0xE8EAED))!]
    )
    let capFont = NSFont.systemFont(ofSize: 16 * hud, weight: .regular)
    let cap = NSAttributedString(
        string: keys,
        attributes: [.font: capFont, .foregroundColor: NSColor(cgColor: color(0xC4C7CC))!, .kern: 0.6]
    )
    let size = string.size()
    let capSize = cap.size()
    let padX: CGFloat = 18 * hud, padY: CGFloat = 9 * hud, gap: CGFloat = 10 * hud, capPadX: CGFloat = 7 * hud,
        capPadY: CGFloat = 2 * hud
    let capW = (capSize.width + 2 * capPadX).rounded(.up)
    let capH = (capSize.height + 2 * capPadY).rounded(.up)
    let w = (padX + size.width + gap + capW + padX * 0.6).rounded(.up)
    let h = (size.height + 2 * padY).rounded(.up)
    let r: CGFloat = 10 * hud
    let box = CGRect(x: 0, y: 0, width: w, height: h)
    let image = bitmap(Int(w), Int(h)) { context in
        context.setFillColor(color(0x1E1F20, 0.5))
        context.addPath(rounded(box, r))
        context.fillPath()
        context.setStrokeColor(color(0xFFFFFF, 0.07))
        context.setLineWidth(1)
        context.addPath(rounded(box.insetBy(dx: 0.5, dy: 0.5), r - 0.5))
        context.strokePath()
        string.draw(at: NSPoint(x: padX, y: (h - size.height) / 2 - font.descender * 0.08))
        let capBox = CGRect(x: padX + size.width + gap, y: ((h - capH) / 2).rounded(), width: capW, height: capH)
        context.setFillColor(color(0xFFFFFF, 0.07))
        context.addPath(rounded(capBox, 5 * hud))
        context.fillPath()
        context.setStrokeColor(color(0xFFFFFF, 0.10))
        context.addPath(rounded(capBox.insetBy(dx: 0.5, dy: 0.5), 5 * hud - 0.5))
        context.strokePath()
        cap.draw(at: NSPoint(x: capBox.minX + capPadX, y: capBox.minY + (capH - capSize.height) / 2))
    }
    let shape = bitmap(Int(w), Int(h)) { context in
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.addPath(rounded(box, r))
        context.fillPath()
    }
    return Chip(image: CIImage(cgImage: image), shape: CIImage(cgImage: shape))
}

func keycap(_ text: String) -> Chip {
    chip(
        text,
        font: NSFont.systemFont(ofSize: 19 * hud, weight: .regular),
        padX: 11 * hud,
        padY: 7 * hud,
        minWidth: 42 * hud,
        radius: 9 * hud
    )
}

/// One ring of a click's wave: an accent stroke and a faint fill, white on a light spot such as the accent Send
/// button, where the accent vanishes.
func ripple(radius: CGFloat, alpha: CGFloat, fill: Bool, onLight: Bool) -> CIImage {
    let side = Int(radius * 2 + 8)
    let tint: UInt32 = onLight ? 0xFFFFFF : 0xCC7832
    let image = bitmap(side, side) { context in
        let circle = CGRect(x: 4, y: 4, width: radius * 2, height: radius * 2)
        if fill {
            context.setFillColor(color(tint, alpha * (onLight ? 0.2 : 0.10)))
            context.fillEllipse(in: circle)
        }
        context.setStrokeColor(color(tint, alpha * (onLight ? 0.85 : 0.4)))
        context.setLineWidth(onLight ? 1.75 : 1.25)
        context.strokeEllipse(in: circle.insetBy(dx: 1, dy: 1))
    }
    return CIImage(cgImage: image)
}

let probe = CIContext(options: [.workingColorSpace: NSNull()])
/// Whether the frame around `spot` is light or the accent itself, read once per click.
var lightUnder: [Int: Bool] = [:]
func isLight(_ frame: CIImage, at spot: CGPoint) -> Bool {
    let area = CGRect(x: spot.x - 6, y: spot.y - 6, width: 12, height: 12)
    let average = frame.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: area)])
    var pixel = [UInt8](repeating: 0, count: 4)
    probe.render(
        average,
        toBitmap: &pixel,
        rowBytes: 4,
        bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
        format: .RGBA8,
        colorSpace: nil
    )
    let luma = 0.2126 * Double(pixel[0]) + 0.7152 * Double(pixel[1]) + 0.0722 * Double(pixel[2])
    return luma > 110 || Int(pixel[0]) - Int(pixel[2]) > 70
}

// Captions: consecutive beats with the same caption make one.
struct Caption {
    var text: String
    var start: Double
    var end: Double
    var chip: Chip
    var lift: CGFloat = 0
}
var captions: [Caption] = []
for beat in timeline.beats {
    if var last = captions.last, last.text == beat.caption {
        last.end = beat.end
        captions[captions.count - 1] = last
    } else if !beat.caption.isEmpty {
        captions.append(
            Caption(
                text: beat.caption,
                start: beat.start + 0.35,
                end: beat.end,
                chip: pill(beat.caption, keys: beat.keys),
                lift: CGFloat(beat.lift ?? 0) * hud
            )
        )
    } else {
        captions.append(Caption(text: "", start: beat.start, end: beat.end, chip: pill(" ")))
    }
}
captions.removeAll { $0.text.isEmpty }
for i in captions.indices where i == captions.count - 1 && timeline.beats.last?.caption == captions[i].text {
    captions[i].end = timeline.duration + 5
}
for i in captions.indices { captions[i].end -= 0.1 }
let keycaps = Dictionary(uniqueKeysWithValues: Set(timeline.keys.map(\.key)).map { ($0, keycap($0)) })

func fade(_ t: Double, _ start: Double, _ end: Double, in fadeIn: Double = 0.35, out fadeOut: Double = 0.3) -> CGFloat {
    if t < start || t > end { return 0 }
    let u = min(1, (t - start) / fadeIn, (end - t) / fadeOut)
    return CGFloat(u * u * (3 - 2 * u))
}

func withAlpha(_ image: CIImage, _ alpha: CGFloat) -> CIImage {
    image.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: alpha)])
}

/// Draws `chip` at `origin`, scaled by `scale` about its centre, as a HUD: a soft shadow, the picture under it
/// blurred strongly, then its tinted face.
func place(_ chip: Chip, at origin: CGPoint, alpha: CGFloat, scale: CGFloat = 1, over under: CIImage) -> CIImage {
    let size = chip.size
    let move = CGAffineTransform(translationX: -size.width / 2, y: -size.height / 2)
        .concatenating(CGAffineTransform(scaleX: scale, y: scale))
        .concatenating(CGAffineTransform(translationX: origin.x + size.width / 2, y: origin.y + size.height / 2))
    let rect = CGRect(origin: .zero, size: size).applying(move).insetBy(dx: -2, dy: -2)
    let shadow = chip.shape.transformed(by: move)
        .applyingFilter(
            "CIColorMatrix",
            parameters: [
                "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0.2 * alpha),
            ]
        )
        .transformed(by: CGAffineTransform(translationX: 0, y: -3))
        .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 10])
        .cropped(to: rect.insetBy(dx: -40, dy: -40))
    let shaded = shadow.composited(over: under)
    let blurred = under.clampedToExtent()
        .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 30])
        .cropped(to: rect)
    let shape = withAlpha(chip.shape.transformed(by: move), alpha)
    let frosted = blurred.applyingFilter(
        "CIBlendWithAlphaMask",
        parameters: [
            kCIInputBackgroundImageKey: shaded,
            kCIInputMaskImageKey: shape,
        ]
    )
    return withAlpha(chip.image.transformed(by: move), alpha).composited(over: frosted)
}

// MARK: - A frame

func frame(_ film: CIImage, at t: Double) -> CIImage {
    let c = cameraAt(t)
    let center = stage(c.cx, c.cy)
    let scale = base * c.z
    let tx = (originX - center.x) * c.z + W / 2
    let ty = (originY - center.y) * c.z + H / 2
    let placeWindow = CGAffineTransform(translationX: tx, y: ty)

    let bg = background.transformed(
        by: CGAffineTransform(translationX: -center.x, y: -center.y)
            .concatenating(CGAffineTransform(scaleX: c.z, y: c.z))
            .concatenating(CGAffineTransform(translationX: W / 2, y: H / 2))
    )
    var out = bg.clampedToExtent().cropped(to: CGRect(x: 0, y: 0, width: W, height: H))
    // The window fills the frame: no rounding, border or shadow. The capture's own round corners are black; they take
    // the colour of the bars next to them.
    let e = film.extent
    let titleBar = film.cropped(to: CGRect(x: e.midX, y: e.maxY - 6, width: 1, height: 1)).clampedToExtent()
        .cropped(to: CGRect(x: e.minX, y: e.midY, width: e.width, height: e.height / 2))
    let statusBar = film.cropped(to: CGRect(x: e.midX, y: e.minY + 4, width: 1, height: 1)).clampedToExtent()
        .cropped(to: CGRect(x: e.minX, y: e.minY, width: e.width, height: e.height / 2))
    let bars = titleBar.composited(over: statusBar)
    let window = film.applyingFilter(
        "CIBlendWithAlphaMask",
        parameters: [
            kCIInputBackgroundImageKey: bars,
            kCIInputMaskImageKey: squareCorners,
        ]
    )
    .applyingFilter("CILanczosScaleTransform", parameters: ["inputScale": scale, "inputAspectRatio": 1.0])
    .transformed(by: placeWindow)
    out = window.composited(over: out).cropped(to: CGRect(x: 0, y: 0, width: W, height: H))

    let pointerAlpha = CGFloat(min(1, max(0, (t - 0.4) / 0.4)))
    if pointerAlpha > 0 {
        let p = pointerPosition(t)
        let at = output(p.x, p.y, c)
        // Three rings from the click's spot, each a little later, growing and fading.
        for (index, click) in timeline.clicks.enumerated() where t >= click.time && t < (click.ends ?? click.time + 0.4)
        {
            let cut = CGFloat(min(1, ((click.ends ?? .infinity) - t) / 0.06))
            let spot = output(CGFloat(click.point[0]), CGFloat(click.point[1]), c)
            let light = lightUnder[index] ?? isLight(out, at: spot)
            lightUnder[index] = light
            for ring in 0..<3 {
                let u = (t - click.time - Double(ring) * 0.05) / 0.3
                guard u > 0, u < 1 else { continue }
                let grow = CGFloat(1 - pow(1 - u, 3))
                let radius = (3 + 13 * grow) * hud
                out = ripple(
                    radius: radius,
                    alpha: CGFloat(1 - u) * (ring == 0 ? 1 : 0.7) * cut,
                    fill: ring == 0,
                    onLight: light
                )
                .transformed(by: CGAffineTransform(translationX: spot.x - radius - 4, y: spot.y - radius - 4))
                .composited(over: out)
            }
        }
        var press: CGFloat = 1
        for click in timeline.clicks where t > click.time - 0.08 && t < click.time + 0.18 {
            let u = t < click.time ? (click.time - t) / 0.08 : (t - click.time) / 0.18
            press = 0.86 + 0.14 * CGFloat(smooth(u))
        }
        if drawsPointer {
            out = withAlpha(cursorImage, pointerAlpha)
                .transformed(
                    by: CGAffineTransform(translationX: -cursorHot.x, y: -cursorHot.y)
                        .concatenating(CGAffineTransform(scaleX: press, y: press))
                        .concatenating(CGAffineTransform(translationX: at.x, y: at.y))
                )
                .composited(over: out)
        }
    }

    // Inside the window, clear of its bottom edge.
    let bottom: CGFloat = originY + 50 * hud
    var right = W / 2
    var captionHeight: CGFloat = 0
    var captionLift: CGFloat = 0
    for caption in captions {
        let alpha = fade(t, caption.start, caption.end)
        guard alpha > 0 else { continue }
        let size = caption.chip.size
        let grown = CGFloat(smooth(min(1, (t - caption.start) / 0.35)))
        let origin = CGPoint(x: ((W - size.width) / 2).rounded(), y: bottom + caption.lift)
        out = place(caption.chip, at: origin, alpha: alpha, scale: 0.96 + 0.04 * grown, over: out)
        right = (W + size.width) / 2
        captionHeight = size.height
        captionLift = caption.lift
    }
    for key in timeline.keys {
        let alpha = fade(t, key.time - 0.08, key.time + 1.1, in: 0.12, out: 0.35)
        guard alpha > 0, let cap = keycaps[key.key] else { continue }
        let size = cap.size
        let x = right + 12 * hud
        let y = bottom + captionLift + max(0, (captionHeight - size.height) / 2) + (1 - alpha) * 6
        out = place(cap, at: CGPoint(x: x.rounded(), y: y.rounded()), alpha: alpha, over: out)
    }
    return out.cropped(to: CGRect(x: 0, y: 0, width: W, height: H))
}

// MARK: - End card

/// The mark of assets/mark.svg, `width` wide.
func markImage(width: CGFloat) -> CIImage {
    let scale = width / 56
    let height = 40 * scale
    let image = bitmap(Int(width + 20), Int(height + 20)) { context in
        context.translateBy(x: 10, y: 10 + height)
        context.scaleBy(x: scale, y: -scale)
        context.translateBy(x: -4, y: -12)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setLineWidth(5)
        let hull = CGMutablePath()
        hull.move(to: CGPoint(x: 7, y: 32))
        hull.addCurve(to: CGPoint(x: 18, y: 42), control1: CGPoint(x: 7, y: 39), control2: CGPoint(x: 12, y: 42))
        hull.addLine(to: CGPoint(x: 26, y: 42))
        hull.addCurve(to: CGPoint(x: 32, y: 48), control1: CGPoint(x: 29, y: 42), control2: CGPoint(x: 31, y: 44))
        hull.addCurve(to: CGPoint(x: 38, y: 42), control1: CGPoint(x: 33, y: 44), control2: CGPoint(x: 35, y: 42))
        hull.addLine(to: CGPoint(x: 46, y: 42))
        hull.addCurve(to: CGPoint(x: 57, y: 32), control1: CGPoint(x: 52, y: 42), control2: CGPoint(x: 57, y: 39))
        context.setStrokeColor(color(0xCC7832))
        context.addPath(hull)
        context.strokePath()
        let prompt = CGMutablePath()
        prompt.move(to: CGPoint(x: 21, y: 16))
        prompt.addLine(to: CGPoint(x: 32, y: 24))
        prompt.addLine(to: CGPoint(x: 21, y: 32))
        context.setStrokeColor(color(0xE6EAEE))
        context.addPath(prompt)
        context.strokePath()
        context.setFillColor(color(0xE6EAEE))
        context.addPath(rounded(CGRect(x: 35, y: 29, width: 10, height: 4.4), 1.4))
        context.fillPath()
    }
    return CIImage(cgImage: image)
}

func textImage(_ text: String, font: NSFont, color hex: UInt32) -> CIImage {
    let string = NSAttributedString(
        string: text,
        attributes: [.font: font, .foregroundColor: NSColor(cgColor: color(hex))!]
    )
    let size = string.size()
    let image = bitmap(Int(size.width.rounded(.up)) + 4, Int(size.height.rounded(.up)) + 4) { _ in
        string.draw(at: NSPoint(x: 2, y: 2))
    }
    return CIImage(cgImage: image)
}

struct CardPart {
    let image: CIImage
    let y: CGFloat
    let delay: Double
}

let cardParts: [CardPart] = {
    let mark = markImage(width: 190)
    let name = textImage("Drakkar", font: NSFont.systemFont(ofSize: 76, weight: .semibold), color: 0xE6EAEE)
    let tagline = textImage(
        "Native ADE for macOS",
        font: NSFont.systemFont(ofSize: 34, weight: .regular),
        color: 0xA9B0B8
    )
    let url = textImage("drakkar.run", font: NSFont.systemFont(ofSize: 34, weight: .medium), color: 0xCC7832)
    let docs = textImage(
        "See everything it can do \u{2192} drakkar.run/docs",
        font: NSFont.systemFont(ofSize: 24, weight: .regular),
        color: 0x7C848D
    )
    let command = chip(
        "brew install --cask denoby/tap/drakkar",
        font: NSFont.monospacedSystemFont(ofSize: 26, weight: .regular),
        padX: 26,
        padY: 14,
        radius: 12
    ).image
    let lift = (H - 1080) / 2  // laid out for 1080, centred in the frame
    return [
        CardPart(image: mark, y: 660 + lift, delay: 0.0),
        CardPart(image: name, y: 565 + lift, delay: 0.15),
        CardPart(image: tagline, y: 500 + lift, delay: 0.35),
        CardPart(image: docs, y: 455 + lift, delay: 0.45),
        CardPart(image: url, y: 375 + lift, delay: 0.55),
        CardPart(image: command, y: 270 + lift, delay: 0.75),
    ]
}()

func endCard(at u: Double) -> CIImage {
    var out = background
    for part in cardParts {
        let alpha = fade(u, part.delay + 0.2, 1000, in: 0.6)
        guard alpha > 0 else { continue }
        let size = part.image.extent.size
        let rise = (1 - alpha) * 16
        out = withAlpha(part.image, alpha)
            .transformed(by: CGAffineTransform(translationX: ((W - size.width) / 2).rounded(), y: part.y - rise))
            .composited(over: out)
    }
    return out.cropped(to: CGRect(x: 0, y: 0, width: W, height: H))
}

// MARK: - Schedule

/// What one output frame shows: film times of segments with their weights, or the end card over the last film frame.
enum Shown {
    case film([(segment: Int, time: Double, weight: CGFloat)])
    case card(Double, from: (Int, Double)?, weight: CGFloat)
}

let crossfade = 0.45
let cardSeconds = 5.0
let cardFade = 0.7

var segments: [(Double, Double)]
var withCard = false
var holdEnd = 0.0
switch mode {
case "readme":
    segments = (timeline.readme ?? [[0, timeline.duration]]).map { ($0[0], $0[1]) }
    holdEnd = 1.0
default:
    segments = [(0, timeline.duration)]
    withCard = mode == "promo"
}

/// Every output frame, in order.
let plan: [Shown] = {
    var shown: [Shown] = []
    let fadeFrames = Int(crossfade * fps)
    for (index, segment) in segments.enumerated() {
        var times: [Double] = []
        var time = segment.0
        while time < segment.1 {
            if let last = times.last {
                for pause in timeline.pauses ?? [] where last < pause[0] && time >= pause[0] {
                    times += Array(repeating: last, count: Int((pause[1] * fps).rounded()))
                }
            }
            times.append(time)
            time += 1 / fps
        }
        var start = 0
        if index > 0, case .film(let last)? = shown.last, !last.isEmpty {
            let overlap = min(fadeFrames, times.count, shown.count)
            for k in 0..<overlap {
                let at = shown.count - overlap + k
                guard case .film(let parts) = shown[at], let before = parts.last else { continue }
                let weight = CGFloat(k + 1) / CGFloat(overlap + 1)
                shown[at] = .film([before, (index, times[k], weight)])
            }
            start = overlap
        }
        for time in times[start...] { shown.append(.film([(index, time, 1)])) }
    }
    if case .film(let last)? = shown.last {
        for _ in 0..<Int(holdEnd * fps) { shown.append(.film(last)) }
    }
    if withCard, case .film(let last)? = shown.last, let end = last.last {
        for k in 0..<Int(cardSeconds * fps) {
            let u = Double(k) / fps
            shown.append(
                .card(u, from: u < cardFade ? (end.segment, end.time) : nil, weight: CGFloat(min(1, u / cardFade)))
            )
        }
    }
    return shown
}()

// MARK: - Render

/// Film frames by time, read in order: the latest at or before each asked time, the one before kept for crossfades.
final class FilmFrames {
    private let output: AVAssetReaderTrackOutput
    private var pending: CMSampleBuffer?
    private var frames: [(Double, CIImage)] = []

    init(_ output: AVAssetReaderTrackOutput) {
        self.output = output
        pending = output.copyNextSampleBuffer()
    }

    func frame(at time: Double) -> CIImage? {
        while let sample = pending, CMSampleBufferGetPresentationTimeStamp(sample).seconds <= time + 0.001 {
            if let pixels = CMSampleBufferGetImageBuffer(sample) {
                let copy = CIImage(cvPixelBuffer: pixels)
                frames.append((CMSampleBufferGetPresentationTimeStamp(sample).seconds, copy))
                if frames.count > 40 { frames.removeFirst(frames.count - 40) }
            }
            pending = output.copyNextSampleBuffer()
        }
        return frames.last { $0.0 <= time + 0.001 }?.1 ?? frames.first?.1
            ?? pending.flatMap(CMSampleBufferGetImageBuffer).map { CIImage(cvPixelBuffer: $0) }
    }
}

let sem = DispatchSemaphore(value: 0)
var failed = false
Task {
    do {
        let asset = AVURLAsset(url: filmURL)
        let track = try await asset.loadTracks(withMediaType: .video).first!
        try? FileManager.default.removeItem(at: outURL)
        let writer = try AVAssetWriter(outputURL: outURL, fileType: .mp4)
        let input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: Int(W),
                AVVideoHeightKey: Int(H),
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: bitrate,
                    AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                    AVVideoMaxKeyFrameIntervalKey: 60,
                    AVVideoExpectedSourceFrameRateKey: 30,
                ],
                AVVideoColorPropertiesKey: [
                    AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                    AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                    AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
                ],
            ]
        )
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: Int(W),
                kCVPixelBufferHeightKey as String: Int(H),
            ]
        )
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        let context = CIContext(options: [.workingColorSpace: srgb, .cacheIntermediates: false])

        // Each segment reads the film from its start; a crossfade needs two readers at once.
        var readers: [Int: (AVAssetReader, FilmFrames)] = [:]
        func film(_ index: Int, at time: Double) throws -> CIImage? {
            if readers[index] == nil {
                let reader = try AVAssetReader(asset: asset)
                reader.timeRange = CMTimeRange(
                    start: CMTime(seconds: max(0, segments[index].0 - 0.2), preferredTimescale: 600),
                    end: CMTime(seconds: segments[index].1 + 0.2, preferredTimescale: 600)
                )
                let out = AVAssetReaderTrackOutput(
                    track: track,
                    outputSettings: [
                        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
                    ]
                )
                reader.add(out)
                reader.startReading()
                readers[index] = (reader, FilmFrames(out))
            }
            return readers[index]!.1.frame(at: time)
        }
        for (index, shown) in plan.enumerated() {
            var image: CIImage
            switch shown {
            case .film(let parts):
                image = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: W, height: H))
                for part in parts {
                    guard let source = try film(part.segment, at: sourceTime(part.time)) else { continue }
                    let composed = frame(source, at: part.time)
                    image = part.weight >= 1 ? composed : withAlpha(composed, part.weight).composited(over: image)
                }
                // A segment no longer shown frees its reader.
                let live = Set(parts.map(\.segment))
                for key in readers.keys where key < (live.min() ?? 0) {
                    readers[key]?.0.cancelReading()
                    readers[key] = nil
                }
            case .card(let u, let from, let weight):
                image = endCard(at: u)
                if let from, let source = try film(from.0, at: from.1) {
                    image = withAlpha(image, weight).composited(over: frame(source, at: from.1))
                }
            }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
            guard let buffer else { continue }
            context.render(image, to: buffer, bounds: CGRect(x: 0, y: 0, width: W, height: H), colorSpace: srgb)
            while !input.isReadyForMoreMediaData { usleep(2000) }
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: CMTimeScale(fps)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        let size = (try FileManager.default.attributesOfItem(atPath: outURL.path)[.size] as! NSNumber).intValue
        print(
            String(
                format: "%@: %.2f s, %.2f MB, %dx%d",
                mode,
                Double(plan.count) / fps,
                Double(size) / 1_048_576,
                Int(W),
                Int(H)
            )
        )

        let made = AVURLAsset(url: outURL)
        let generator = AVAssetImageGenerator(asset: made)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let frames = 12
        let columns = 3
        let thumbW = 800
        let thumbH = 450
        let label = 36
        let rows = frames / columns
        let sheet = NSImage(size: NSSize(width: thumbW * columns, height: (thumbH + label) * rows))
        var images: [(Double, CGImage)] = []
        let length = Double(plan.count) / fps
        for i in 0..<frames {
            let t = min(length - 0.05, length * Double(i) / Double(frames - 1))
            let (image, _) = try await generator.image(at: CMTime(seconds: t, preferredTimescale: 600))
            images.append((t, image))
        }
        sheet.lockFocus()
        NSColor.black.setFill()
        NSRect(origin: .zero, size: sheet.size).fill()
        for (i, (t, image)) in images.enumerated() {
            let x = (i % columns) * thumbW
            let y = Int(sheet.size.height) - (i / columns + 1) * (thumbH + label)
            NSImage(cgImage: image, size: .zero).draw(in: NSRect(x: x, y: y, width: thumbW, height: thumbH))
            (String(format: "%.1f s", t) as NSString).draw(
                at: NSPoint(x: x + 8, y: y + thumbH + 6),
                withAttributes: [.font: NSFont.systemFont(ofSize: 22), .foregroundColor: NSColor.white]
            )
        }
        sheet.unlockFocus()
        let rep = NSBitmapImageRep(data: sheet.tiffRepresentation!)!
        try rep.representation(using: .png, properties: [:])!.write(to: sheetURL)
    } catch {
        print("error: \(error)")
        failed = true
    }
    sem.signal()
}
sem.wait()
exit(failed ? 1 : 0)
