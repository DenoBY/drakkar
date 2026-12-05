# Clicks and key taps for the promo, synthesized: usage sfx.py <edit.timeline.json> <sync.json> <duration> <out.wav>
# sync.json: where the take shows what is typed and what the keys do, measured on its raw film (film times):
# {"typed": [[text, [[frame time, characters shown], ...]], ...], "returns": [submit frame, ...]}
import json, math, random, struct, sys, wave

RATE = 48000
timeline = json.load(open(sys.argv[1]))
sync = json.load(open(sys.argv[2]))
duration = float(sys.argv[3])
out = [0.0] * int(duration * RATE + RATE)
random.seed(7)

PAUSES = timeline.get("pauses", [])

def shown(t):
    # Film time to video time: every pause before it delays it.
    return t + sum(seconds for at, seconds in PAUSES if t >= at)

def add(t, samples, gain):
    start = int(shown(t) * RATE)
    for i, v in enumerate(samples):
        if 0 <= start + i < len(out):
            out[start + i] += v * gain

def click():
    # A soft trackpad-like click: a short bright tick over a small low body.
    n = int(0.045 * RATE)
    s = []
    lp = 0.0
    for i in range(n):
        t = i / RATE
        noise = random.uniform(-1, 1)
        lp += 0.35 * (noise - lp)
        tick = lp * math.exp(-t / 0.0025)
        body = math.sin(2 * math.pi * 210 * t) * math.exp(-t / 0.012) * 0.55
        snap = math.sin(2 * math.pi * 2400 * t) * math.exp(-t / 0.0012) * 0.25
        s.append(tick * 0.8 + body + snap)
    return s

def biquad_bandpass(x, f0, q):
    # RBJ band-pass (constant 0 dB peak gain).
    w = 2 * math.pi * f0 / RATE
    alpha = math.sin(w) / (2 * q)
    b0, b2 = alpha, -alpha
    a0, a1, a2 = 1 + alpha, -2 * math.cos(w), 1 - alpha
    y = []
    x1 = x2 = y1 = y2 = 0.0
    for v in x:
        o = (b0 * v + b2 * x2 - a1 * y1 - a2 * y2) / a0
        x2, x1, y2, y1 = x1, v, y1, o
        y.append(o)
    return y

def tap(space=False):
    # A laptop key: a short soft click over a little low "thock", both from noise (no tone, no ring),
    # every key a fresh one: pitch within 5 %, its own noise; ~20 ms, a deeper and longer one for the space bar.
    pitch = random.uniform(0.95, 1.05)
    n = int((0.028 if space else 0.020) * RATE)
    noise = [random.uniform(-1, 1) for _ in range(n)]
    click = biquad_bandpass(noise, 3200 * pitch, 0.9)
    body = biquad_bandpass([random.uniform(-1, 1) for _ in range(n)], (170 if space else 260) * pitch, 0.8)
    s = []
    for i in range(n):
        t = i / RATE
        attack = min(1.0, t / 0.0004)
        fade = min(1.0, (n - i) / (0.004 * RATE))
        c = click[i] * math.exp(-t / 0.0018) * (0.6 if space else 0.8)
        b = body[i] * math.exp(-t / (0.0070 if space else 0.0050)) * (2.6 if space else 2.0)
        s.append((c + b) * attack * fade)
    peak = max(abs(v) for v in s) or 1
    return [v / peak for v in s]

def peak_db(db):
    return 10 ** (db / 20)

for c in timeline["clicks"]:
    add(c["time"], click(), peak_db(-17))

# Characters typed, frame by frame: for each passage, the film's frames with how many characters each shows (from the
# last frame before the first one). Each character gets a tap ~15 ms before the frame it first shows in; several in one
# frame are spread evenly over the interval since the previous frame. A Return sounds on the frame its line submits.
# Return: one slightly deeper key, same timbre and level as the typing. ⌘S makes no sound: only its keycap shows.
TYPED = sync["typed"]
SHOWN_RETURNS = sync["returns"]
AHEAD = 0.015

def taps(text, frames):
    times = []
    for (before, shown_before), (at, shown) in zip(frames, frames[1:]):
        k = shown - shown_before
        for j in range(k):
            index = shown_before + j
            times.append((before + (at - before) * (j + 1) / k - AHEAD, text[index] == " "))
    return times

def level():
    return peak_db(-30 + random.uniform(-2, 2))

for text, frames in TYPED:
    for t, space in taps(text, frames):
        add(t, tap(space), level())
for t in SHOWN_RETURNS:
    add(t, tap(True), level())

peak = max(abs(v) for v in out) or 1
with wave.open(sys.argv[4], "wb") as w:
    w.setnchannels(2)
    w.setsampwidth(2)
    w.setframerate(RATE)
    frames = bytearray()
    for v in out:
        x = int(max(-1, min(1, v)) * 32767)
        frames += struct.pack("<hh", x, x)
    w.writeframes(bytes(frames))
print("peak dBFS %.1f" % (20 * math.log10(peak)))
