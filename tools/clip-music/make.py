"""Composes the background music of voice clips: one soft loop per mood, made from sine waves only,
so there is nothing to license. Needs numpy, scipy and ffmpeg.

    python3 tools/clip-music/make.py        writes ios-app/SlowClawApp/VoiceClips/Music/clip-<mood>.m4a

Each file is a loop followed by TAIL seconds of its own beginning. The app blends that tail over the
start of the next round (ClipAudio.loop), so the seam cannot be heard. Keep TAIL the same there.
"""
import pathlib, subprocess, tempfile
import numpy as np
from scipy.io import wavfile
from scipy.signal import butter, fftconvolve, sosfilt

SR, TAIL, BARS = 44100, 2.0, 16
OUT = pathlib.Path(__file__).resolve().parents[2] / "ios-app/SlowClawApp/VoiceClips/Music"

# mood: beats a minute, then a bass note and four chord notes for each bar of the pattern
MOODS = {
    "calm": (66, [(41, [60, 64, 67, 69]), (48, [60, 64, 67, 71]), (45, [60, 64, 67, 72]), (43, [59, 62, 67, 69])]),
    "warm": (80, [(48, [64, 67, 71, 74]), (45, [64, 67, 69, 72]), (41, [60, 65, 69, 76]), (43, [62, 65, 69, 71])]),
    "bright": (100, [(50, [62, 66, 69, 73]), (45, [61, 64, 69, 71]), (47, [62, 66, 69, 71]), (43, [62, 67, 71, 74])]),
    "wonder": (74, [(45, [60, 64, 67, 71]), (41, [60, 64, 69, 72]), (48, [60, 64, 67, 74]), (43, [59, 62, 69, 71])]),
    "tense": (72, [(45, [60, 64, 69, 71]), (41, [60, 65, 68, 72]), (38, [60, 62, 65, 69]), (40, [59, 62, 64, 68])]),
}
HITS = [[1, 0, 1, 0, 0, 1, 0, 1], [0, 1, 0, 0, 1, 0, 1, 0], [1, 0, 0, 1, 0, 1, 0, 0], [1, 0, 1, 0, 0, 0, 0, 0]]


def times(d): return np.arange(int(d * SR)) / SR
def freq(m): return 440 * 2 ** ((m - 69) / 12)


def keys(m, d):
    t = times(d); w = 2 * np.pi * freq(m) * t
    return np.sin(w + 1.1 * np.exp(-t * 4) * np.sin(w)) * np.exp(-t * 1.1) * np.minimum(1, t / .012) * np.minimum(1, (d - t) / .1)


def pad(m, d):
    t = times(d); w = 2 * np.pi * freq(m) * t
    return (np.sin(w) + np.sin(w * 1.003) + .3 * np.sin(2 * w)) * np.sin(np.pi * t / d) ** 2


def bell(m):
    t = times(1.6); w = 2 * np.pi * freq(m) * t
    return (np.sin(w) * np.exp(-t * 4) + .2 * np.sin(3.98 * w) * np.exp(-t * 16)) * np.minimum(1, t / .003) * np.minimum(1, (1.6 - t) / .1)


def bass(m, d):
    t = times(d); w = 2 * np.pi * freq(m) * t
    return (np.sin(w) + .2 * np.sin(2 * w)) * np.exp(-t * 1.2) * np.minimum(1, t / .02) * np.minimum(1, (d - t) / .08)


def compose(bpm, chords, seed):
    beat = 60 / bpm; bar = 4 * beat; n = int(round(BARS * bar * SR))
    out = np.zeros((n, 2)); rng = np.random.default_rng(seed)

    def add(t, x, gain, pan=0.0):
        # Notes that ring past the end come back at the start: that is what makes it a loop.
        i = (int(t * SR) + np.arange(len(x))) % n
        out[i, 0] += x * gain * np.sqrt((1 - pan) / 2)
        out[i, 1] += x * gain * np.sqrt((1 + pan) / 2)

    for b in range(BARS):
        root, notes = chords[b % 4]; t = b * bar
        for k, m in enumerate(notes):
            add(t + k * .02, keys(m, bar * 1.1), .10, (k - 1.5) * .3)
            add(t - bar * .25, pad(m, bar * 1.5), .022, (1.5 - k) * .4)
        add(t, bass(root, bar * .9), .17)
        if b % 8 >= 2:  # the melody rests for two bars, twice in each loop
            for k, hit in enumerate(HITS[b % 4]):
                if hit: add(t + k * beat / 2, bell(int(rng.choice(notes)) + 12), .055, .35 * (-1) ** k)
    ir = rng.standard_normal((int(1.8 * SR), 2)) * np.exp(-times(1.8) * 3.5)[:, None]
    ir = sosfilt(butter(2, [250, 4500], "band", fs=SR, output="sos"), ir, axis=0)
    ir /= np.sqrt((ir ** 2).sum(0))
    for c in (0, 1):
        wet = fftconvolve(np.concatenate([out[:, c]] * 2), ir[:, c])[n:2 * n]
        out[:, c] += .3 * wet
    return out / np.sqrt((out ** 2).mean()) * 10 ** (-22 / 20)


OUT.mkdir(parents=True, exist_ok=True)
for seed, (mood, (bpm, chords)) in enumerate(MOODS.items()):
    x = compose(bpm, chords, seed + 5)
    x = np.concatenate([x, x[:int(TAIL * SR)]])
    peak = abs(x).max()
    assert peak < .98, (mood, peak)
    with tempfile.TemporaryDirectory() as d:
        wavfile.write(f"{d}/a.wav", SR, (x * 32767).astype(np.int16))
        subprocess.run(["ffmpeg", "-y", "-v", "error", "-i", f"{d}/a.wav", "-c:a", "aac", "-b:a", "96k",
                        "-movflags", "+faststart", str(OUT / f"clip-{mood}.m4a")], check=True)
    print(f"{mood}: {len(x) / SR:.1f} s, peak {peak:.2f}")
