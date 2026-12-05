import AVFoundation

// usage: music <seconds> <drop> <out-music.wav> [clicks.wav <out-mix.wav>]: drop = the video time of the merge
// An original, upbeat bed for the promo, synthesized, 120 BPM in D: a plucked 16th arpeggio with a ping-pong delay
// from 0 s, an 8th bassline and a short four-on-the-floor kick from ~1 s, a clap on 2 and 4 from ~4 s, off-beat
// hats from ~8 s, short pad chords D–A–Bm–G (two bars each); a riser and opening filter into the merge (the drop,
// on a bar line and on D), the full groove after it, and a bright ending hit on the end card (its last 5 s) with its
// tail fading over the last 1.5 s.
// The music is set to about -22 LUFS (BS.1770, gated); with clicks it goes under them, the clicks raised 9 dB so they
// and the key taps stay on top.

let rate = 48000.0
let args = CommandLine.arguments
let seconds = Double(args[1])!
let n = Int(seconds * rate)
let bpm = 120.0
let beat = 60 / bpm
let bar = beat * 4
let sixteenth = beat / 4
let drop = Double(args[2])!
/// The bar grid: a bar line falls on the drop; the first bar starts at or before 0.
let origin = drop.truncatingRemainder(dividingBy: bar) - bar
func posMod(_ a: Int, _ m: Int) -> Int { ((a % m) + m) % m }
let ending = seconds - 5  // the end card: its last 5 s

var left = [Double](repeating: 0, count: n)
var right = [Double](repeating: 0, count: n)
/// SplitMix64 with a fixed seed: the same edit always makes the same music.
struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
var rng = Seeded(state: 7)
func noise() -> Double { Double.random(in: -1...1, using: &rng) }
func hz(_ midi: Double) -> Double { 440 * pow(2, (midi - 69) / 12) }
func smooth(_ x: Double) -> Double { let c = min(1, max(0, x)); return c * c * (3 - 2 * c) }
func saw(_ phase: Double) -> Double { 2 * (phase - floor(phase)) - 1 }
func square(_ phase: Double) -> Double { phase - floor(phase) < 0.5 ? 1 : -1 }
func add(_ i: Int, _ v: Double, pan: Double = 0) {
    guard i >= 0 && i < n else { return }
    left[i] += v * (1 - pan)
    right[i] += v * (1 + pan)
}

/// Overall shape: a short fade in, the last 1.5 s fading out.
func master(_ t: Double) -> Double { smooth(t / 0.3) * (1 - smooth((t - (seconds - 1.5)) / 1.5)) }
/// 0 before the build, rising to 1 at the drop.
func build(_ t: Double) -> Double { smooth((t - (drop - 4)) / 4) * (t < drop ? 1 : 0) }
/// The groove's energy: lighter before the drop, full after it.
func energy(_ t: Double) -> Double { t < drop ? 0.8 : 1 }

// MARK: Chords: D, A, Bm, G, two bars each.
struct Chord { let bass: Double; let tones: [Double] }
let progression = [
    Chord(bass: 38, tones: [62, 66, 69, 74]),  // D
    Chord(bass: 45, tones: [61, 64, 69, 73]),  // A
    Chord(bass: 47, tones: [62, 66, 71, 74]),  // Bm
    Chord(bass: 43, tones: [62, 67, 71, 74]),  // G
]
func chord(at t: Double) -> Chord { progression[posMod(Int(floor((t - drop) / (2 * bar))), progression.count)] }

// MARK: Arpeggio: 16th plucks, saw + square, a closing low-pass, from 0 s; then a ping-pong delay.
var arpL = [Double](repeating: 0, count: n), arpR = [Double](repeating: 0, count: n)
do {
    let pattern = [0, 1, 2, 3, 2, 1, 2, 3, 0, 2, 1, 3, 2, 3, 1, 2]
    var step = 0
    while origin + Double(step) * sixteenth < ending - 0.001 {
        let t0 = origin + Double(step) * sixteenth
        if t0 < 0 { step += 1; continue }
        let f = hz(chord(at: t0).tones[pattern[step % 16]])
        let accent = step % 4 == 0 ? 1.0 : (step % 2 == 0 ? 0.8 : 0.65)
        let open = 2200 + 1600 * build(t0) + (t0 >= drop ? 800 : 0)
        let start = Int(t0 * rate), len = Int(0.25 * rate)
        var p1 = 0.0, p2 = 0.0, l1 = 0.0, l2 = 0.0
        let pan = step % 2 == 0 ? -0.2 : 0.2
        for i in 0..<len where start + i < n {
            let t = Double(i) / rate
            p1 += f / rate
            p2 += f * 1.004 / rate
            let s = 0.6 * saw(p1) + 0.4 * square(p2)
            let cutoff = 700 + open * exp(-t / 0.05)
            let a = 1 - exp(-2 * .pi * cutoff / rate)
            l1 += a * (s - l1)
            l2 += a * (l1 - l2)
            let v = l2 * min(1, t / 0.002) * exp(-t / 0.07) * 0.11 * accent * master(t0) * energy(t0)
            arpL[start + i] += v * (1 - pan)
            arpR[start + i] += v * (1 + pan)
        }
        step += 1
    }
    // Ping-pong: a dotted-8th echo, left to right and back.
    let d = Int(3 * sixteenth * rate)
    for i in d..<n {
        let echoL = arpR[i - d] * 0.32, echoR = arpL[i - d] * 0.32
        arpL[i] += echoL
        arpR[i] += echoR
    }
    for i in 0..<n { left[i] += arpL[i]; right[i] += arpR[i] }
}

// MARK: Bass: 8ths on the root, the octave on the bar's last 8th, from ~1 s.
do {
    var step = 0
    while origin + Double(step) * beat / 2 < ending - 0.001 {
        let t0 = origin + Double(step) * beat / 2
        if t0 < 0.9 { step += 1; continue }
        if t0 >= drop - beat && t0 < drop { step += 1; continue }  // a breath before the drop
        let root = chord(at: t0).bass
        let f = hz(step % 8 == 7 ? root + 12 : root)
        let start = Int(t0 * rate), len = Int(0.24 * rate)
        var p = 0.0, lp = 0.0
        let a = 1 - exp(-2 * .pi * 900 / rate)
        for i in 0..<len {
            let t = Double(i) / rate
            p += f / rate
            let s = 0.7 * sin(2 * .pi * p) + 0.3 * saw(p)
            lp += a * (s - lp)
            let env = min(1, t / 0.004) * (t < 0.18 ? 1 : exp(-(t - 0.18) / 0.02))
            add(start + i, lp * env * 0.16 * master(t0) * energy(t0))
        }
        step += 1
    }
}

// MARK: Drums.
func kick(at t0: Double, gain: Double) {
    let start = Int(t0 * rate), len = Int(0.22 * rate)
    var p = 0.0
    for i in 0..<len {
        let t = Double(i) / rate
        p += (52 + 110 * exp(-t / 0.018)) / rate
        let click = noise() * exp(-t / 0.002) * 0.25
        add(start + i, (sin(2 * .pi * p) * exp(-t / 0.07) + click) * min(1, t / 0.001) * gain)
    }
}
func clap(at t0: Double, gain: Double) {
    let start = Int(t0 * rate), len = Int(0.2 * rate)
    var lp = 0.0, hp = 0.0, prev = 0.0
    for i in 0..<len {
        let t = Double(i) / rate
        let x = noise()
        lp += 0.45 * (x - lp)  // a band around 1–3 kHz
        hp = 0.93 * (hp + lp - prev)
        prev = lp
        // Three quick bursts, then the tail.
        let bursts = [0.0, 0.009, 0.018].map { t >= $0 ? exp(-(t - $0) / 0.004) : 0 }.reduce(0, +)
        let env = bursts * 0.5 + (t >= 0.018 ? exp(-(t - 0.018) / 0.06) : 0)
        add(start + i, hp * env * gain, pan: 0.05)
    }
}
func hat(at t0: Double, gain: Double) {
    let start = Int(t0 * rate), len = Int(0.06 * rate)
    var hp = 0.0, prev = 0.0
    for i in 0..<len {
        let t = Double(i) / rate
        let x = noise()
        hp = 0.55 * (hp + x - prev)  // above ~5 kHz; the clean-up low-pass takes the top off
        prev = x
        add(start + i, hp * exp(-t / 0.018) * gain, pan: 0.25)
    }
}
do {
    var b = 0
    while origin + Double(b) * beat < ending - 0.001 {
        let t = origin + Double(b) * beat
        if t < 0.9 { b += 1; continue }  // from ~1 s
        let inBreath = t >= drop - bar / 2 && t < drop
        if !inBreath { kick(at: t, gain: 0.5 * master(t) * energy(t)) }
        if t >= 4 && b % 2 == 1 && !inBreath { clap(at: t, gain: 0.32 * master(t) * energy(t)) }
        if t >= 8 && !inBreath { hat(at: t + beat / 2, gain: (t >= drop ? 0.09 : 0.06) * master(t)) }
        b += 1
    }
    // A short snare roll into the drop.
    var t = drop - bar / 2
    while t < drop - 0.001 {
        clap(at: t, gain: 0.12 + 0.18 * (t - (drop - bar / 2)) / (bar / 2))
        t += sixteenth
    }
}

// MARK: Pads: short chords under the groove, a stab on each beat 1 and the "and" of 2.
func padChord(_ c: Chord, at t0: Double, length: Double, gain: Double) {
    let start = Int(t0 * rate), len = Int((length + 0.5) * rate)
    for (k, note) in c.tones.dropLast().enumerated() {
        let f = hz(note - 12)
        var p1 = Double.random(in: 0..<1, using: &rng), p2 = 0.0, lp = 0.0
        let a = 1 - exp(-2 * .pi * 1400 / rate)
        let pan = (Double(k) - 1) * 0.3
        for i in 0..<len {
            let t = Double(i) / rate
            p1 += f * 1.003 / rate
            p2 += f * 0.997 / rate
            lp += a * (0.5 * saw(p1) + 0.5 * saw(p2) - lp)
            let env = smooth(t / 0.03) * (t < length ? 1 : exp(-(t - length) / 0.12))
            add(start + i, lp * env * gain, pan: pan)
        }
    }
}
do {
    var b = 0
    while origin + Double(b) * bar < ending - 0.001 {
        let t = origin + Double(b) * bar
        if t < 0 { b += 1; continue }
        let g = (t >= drop ? 0.05 : 0.038) * master(t)
        padChord(chord(at: t), at: t, length: beat * 1.2, gain: g)
        padChord(chord(at: t), at: t + beat * 2.5, length: beat * 1.0, gain: g * 0.8)
        b += 1
    }
}

// MARK: The build: a noise riser opening up into the drop.
do {
    let t0 = drop - 4
    let start = Int(t0 * rate), len = Int(4 * rate)
    var lp = 0.0
    for i in 0..<len {
        let t = Double(i) / rate
        let cutoff = 400 + 4000 * smooth(t / 4)
        lp += (1 - exp(-2 * .pi * cutoff / rate)) * (noise() - lp)
        add(start + i, lp * 0.12 * pow(t / 4, 2), pan: 0.15 * sin(2 * .pi * t * 0.7))
    }
}

// MARK: The ending: a bright D hit on the end card, its tail into the fade.
do {
    kick(at: ending, gain: 0.5)
    let hit = Chord(bass: 38, tones: [62, 66, 69, 74])
    padChord(hit, at: ending, length: 2.4, gain: 0.06)
    for (k, note) in [74.0, 78, 81, 86].enumerated() {
        let start = Int((ending + Double(k) * 0.03) * rate), len = Int(4.8 * rate)
        var p = 0.0, lp = 0.0
        let f = hz(note)
        for i in 0..<len {
            let t = Double(i) / rate
            p += f / rate
            lp +=
                (1 - exp(-2 * .pi * (900 + 2600 * exp(-t / 0.3)) / rate)) * (0.6 * saw(p) + 0.4 * sin(2 * .pi * p) - lp)
            add(
                start + i,
                lp * min(1, t / 0.003) * exp(-t / 1.5) * 0.05 * master(ending + t),
                pan: (Double(k) - 1.5) * 0.25
            )
        }
    }
    let bassStart = Int(ending * rate)
    var p = 0.0
    for i in 0..<Int(4.8 * rate) {
        let t = Double(i) / rate
        p += hz(38) / rate
        add(bassStart + i, sin(2 * .pi * p) * exp(-t / 1.2) * min(1, t / 0.004) * 0.14 * master(ending + t))
    }
}

// MARK: Reverb: four damped combs and two allpasses per side.
func reverb(_ x: [Double], combs: [Int], allpasses: [Int]) -> [Double] {
    var wet = [Double](repeating: 0, count: x.count)
    for d in combs {
        var buf = [Double](repeating: 0, count: d), idx = 0, damp = 0.0
        for i in 0..<x.count {
            let y = buf[idx]
            damp += 0.35 * (y - damp)
            buf[idx] = x[i] + damp * 0.82
            idx = (idx + 1) % d
            wet[i] += y / Double(combs.count)
        }
    }
    for d in allpasses {
        var buf = [Double](repeating: 0, count: d), idx = 0
        for i in 0..<wet.count {
            let b = buf[idx]
            let y = -wet[i] + b
            buf[idx] = wet[i] + b * 0.5
            idx = (idx + 1) % d
            wet[i] = y
        }
    }
    return wet
}
let wetL = reverb(left, combs: [1557, 1617, 1491, 1422].map { $0 * 48 / 44 }, allpasses: [225, 556])
let wetR = reverb(right, combs: [1580, 1640, 1514, 1445].map { $0 * 48 / 44 }, allpasses: [248, 579])
for i in 0..<n { left[i] = left[i] * 0.85 + wetL[i] * 0.22; right[i] = right[i] * 0.85 + wetR[i] * 0.22 }

// MARK: Clean-up: no DC (high-pass 30 Hz), nothing harsh (low-pass 7 kHz, two poles).
func clean(_ x: inout [Double]) {
    let hpA = exp(-2 * .pi * 30 / rate)
    let lpA = 1 - exp(-2 * .pi * 7000 / rate)
    var px = 0.0, hp = 0.0, l1 = 0.0, l2 = 0.0
    for i in 0..<x.count {
        hp = hpA * (hp + x[i] - px)
        px = x[i]
        l1 += lpA * (hp - l1)
        l2 += lpA * (l1 - l2)
        x[i] = l2
    }
}
clean(&left)
clean(&right)

// MARK: Loudness (BS.1770: K-weighting, 400 ms blocks, absolute and relative gates).
func biquad(_ x: [Double], _ b: [Double], _ a: [Double]) -> [Double] {
    var y = [Double](repeating: 0, count: x.count)
    var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
    for i in 0..<x.count {
        let o = b[0] * x[i] + b[1] * x1 + b[2] * x2 - a[1] * y1 - a[2] * y2
        x2 = x1; x1 = x[i]; y2 = y1; y1 = o
        y[i] = o
    }
    return y
}
func kWeighted(_ x: [Double]) -> [Double] {
    // The 48 kHz coefficients from the standard.
    let shelf = biquad(
        x,
        [1.53512485958697, -2.69169618940638, 1.19839281085285],
        [1, -1.69065929318241, 0.73248077421585]
    )
    return biquad(shelf, [1, -2, 1], [1, -1.99004745483398, 0.99007225036621])
}
func lufs(_ l: [Double], _ r: [Double]) -> Double {
    let kl = kWeighted(l), kr = kWeighted(r)
    let block = Int(0.4 * rate), hop = Int(0.1 * rate)
    var powers: [Double] = []
    var s = 0
    while s + block <= kl.count {
        var p = 0.0
        for i in s..<(s + block) { p += kl[i] * kl[i] + kr[i] * kr[i] }
        powers.append(p / Double(block))
        s += hop
    }
    let loud = { (p: Double) in -0.691 + 10 * log10(max(p, 1e-12)) }
    let abs = powers.filter { loud($0) > -70 }
    let rel = loud(abs.reduce(0, +) / Double(max(abs.count, 1))) - 10
    let gated = abs.filter { loud($0) > rel }
    return loud(gated.reduce(0, +) / Double(max(gated.count, 1)))
}
let target = -22.0
let measured = lufs(left, right)
let gain = pow(10, (target - measured) / 20)
for i in 0..<n { left[i] *= gain; right[i] *= gain }
let peak = zip(left, right).map { max(abs($0), abs($1)) }.max()!
let dc = (left.reduce(0, +) + right.reduce(0, +)) / Double(2 * n)
print(
    String(
        format: "music: %.1f LUFS -> %.1f LUFS, peak %.1f dBFS, DC %.1e",
        measured,
        lufs(left, right),
        20 * log10(peak),
        dc
    )
)

func write(_ l: [Double], _ r: [Double], to path: String) {
    let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: false)!
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(l.count))!
    buffer.frameLength = AVAudioFrameCount(l.count)
    for i in 0..<l.count {
        buffer.floatChannelData![0][i] = Float(max(-1, min(1, l[i])))
        buffer.floatChannelData![1][i] = Float(max(-1, min(1, r[i])))
    }
    let url = URL(fileURLWithPath: path)
    try? FileManager.default.removeItem(at: url)
    let file = try! AVAudioFile(
        forWriting: url,
        settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
        ],
        commonFormat: .pcmFormatFloat32,
        interleaved: false
    )
    try! file.write(from: buffer)
}
write(left, right, to: args[3])

if args.count > 5 {
    let clicks = try! AVAudioFile(forReading: URL(fileURLWithPath: args[4]))
    let buf = AVAudioPCMBuffer(pcmFormat: clicks.processingFormat, frameCapacity: AVAudioFrameCount(clicks.length))!
    try! clicks.read(into: buf)
    var ml = left, mr = right
    let channels = Int(buf.format.channelCount)
    let sfxGain = pow(10, 9 / 20.0)
    for i in 0..<min(n, Int(buf.frameLength)) {
        ml[i] += Double(buf.floatChannelData![0][i]) * sfxGain
        mr[i] += Double(buf.floatChannelData![channels > 1 ? 1 : 0][i]) * sfxGain
    }
    let mixPeak = zip(ml, mr).map { max(abs($0), abs($1)) }.max()!
    print(String(format: "mix: %.1f LUFS, peak %.1f dBFS", lufs(ml, mr), 20 * log10(mixPeak)))
    write(ml, mr, to: args[5])
}
