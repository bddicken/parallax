#!/usr/bin/env python3
"""Mixes the effects' sounds in Support/Sounds from public domain recordings.

Only needed to change them; the results are checked in. Usage:
  scripts/make-effect-sounds.py <recordings folder> [output folder]
The folder holds ia/ and vsco/, with the files listed in
Support/Sounds/README.md. Needs numpy, ffmpeg, and macOS's afconvert.
"""
import pathlib
import re
import subprocess
import sys

import numpy as np

RATE = 48000
rng = np.random.default_rng(7)


def load(path, start=0.0, seconds=None, speed=1.0):
    """Stereo samples. A speed below 1 is slower and deeper."""
    cut = ["-ss", str(start)] + (["-t", str(seconds)] if seconds else [])
    raw = subprocess.run(["ffmpeg", "-v", "error", *cut, "-i", str(path), "-f", "f32le", "-ac", "2", "-ar", str(RATE), "-"],
                         check=True, capture_output=True).stdout
    x = np.frombuffer(raw, np.float32).reshape(-1, 2).astype(np.float64)
    return resample(x, speed)


def resample(x, speed):
    if speed == 1:
        return x
    at = np.arange(0, len(x) - 1, speed)
    return np.stack([np.interp(at, np.arange(len(x)), x[:, c]) for c in (0, 1)], 1)


def onset(x, share=0.12):
    """Drops what comes before the sound starts."""
    level = np.abs(x).max(1)
    return x[max(0, int(np.argmax(level > level.max() * share)) - 96):]


def band(x, low=0, high=None, order=2):
    f = np.fft.rfftfreq(len(x), 1 / RATE)
    g = np.ones_like(f)
    if low:
        g *= 1 / np.sqrt(1 + (low / np.maximum(f, 1e-3)) ** (2 * order))
    if high:
        g *= 1 / np.sqrt(1 + (f / high) ** (2 * order))
    return np.fft.irfft(np.fft.rfft(x, axis=0) * g[:, None], len(x), axis=0)


def fade(x, seconds, attack=0.0):
    x = x.copy()
    n = min(len(x), int(seconds * RATE))
    if n:
        x[-n:] *= (np.cos(np.linspace(0, np.pi, n)) * 0.5 + 0.5)[:, None]
    a = int(attack * RATE)
    if a:
        x[:a] *= np.linspace(0, 1, a)[:, None]
    return x


def rms(x):
    """Of the loudest 100 ms."""
    p = np.convolve((x ** 2).mean(1), np.ones(4800) / 4800, "valid") if len(x) > 4800 else [(x ** 2).mean()]
    return float(np.sqrt(np.max(p)))


def even(x, level=0.1):
    return x * level / rms(x)


class Mix:
    def __init__(self, seconds):
        self.x = np.zeros((int(seconds * RATE), 2))

    def add(self, x, at=0.0, gain=1.0, pan=0.0):
        i = int(at * RATE)
        n = min(len(x), len(self.x) - i)
        lr = np.array([np.cos((pan + 1) * np.pi / 4), np.sin((pan + 1) * np.pi / 4)]) * np.sqrt(2)
        self.x[i:i + n] += x[:n] * lr * gain


def room(x, seconds, bright, dark, gain, before=0.015):
    """In a space: noise that dies away, its highs first."""
    n = int(seconds * 1.2 * RATE)
    t = np.arange(n) / RATE
    ir = np.zeros((n, 2))
    edges = np.geomspace(60, bright, 9)
    for i, (low, high) in enumerate(zip(edges[:-1], edges[1:])):
        length = seconds * (1 - (1 - dark) * i / 7)
        ir += band(rng.standard_normal((n, 2)), low, high, 3) * np.exp(-6.9 * t / length)[:, None]
    ir /= np.sqrt((ir ** 2).sum(0))
    lead = np.zeros((int(before * RATE), 2))
    ir = np.concatenate([lead, ir])
    size = len(x) + len(ir)
    wet = np.fft.irfft(np.fft.rfft(x, size, axis=0) * np.fft.rfft(ir, size, axis=0), size, axis=0)[:len(x)]
    return x + wet * gain


def finish(x, drive, end):
    x = band(x, 22)
    x = x / np.abs(x).max()
    return fade(np.tanh(x * drive) / np.tanh(drive), end, 0.0005)


def bomb(src):
    m = Mix(4.6)
    main = onset(load(src / "ia/boom2.wav"))
    # The blast slowed down is a bigger, deeper one; at full speed on top it
    # keeps its crack.
    m.add(even(fade(resample(main, 0.72), 1.5)), 0, 1.0)
    m.add(even(fade(resample(main, 0.5), 1.5)), 0.01, 0.75)
    m.add(even(band(main, 500)[:RATE * 2]), 0, 0.45)
    # A second recording each side, for width, and its long rumble.
    far = onset(load(src / "ia/boom1.wav", 0, 9))
    m.add(even(fade(resample(far, 0.8), 2.5)[:int(4.5 * RATE)]) * np.exp(-np.arange(int(4.5 * RATE)) / RATE / 1.3)[:, None], 0.012, 0.6, -0.7)
    far = onset(load(src / "ia/boom3.wav", 0, 6))
    m.add(even(fade(resample(far, 0.7)[:int(3 * RATE)], 1)), 0.02, 0.4, 0.7)
    # The part you feel.
    t = np.arange(int(3 * RATE)) / RATE
    sub = np.sin(2 * np.pi * (31 * t + (58 - 31) * 0.22 * (1 - np.exp(-t / 0.22)))) * np.exp(-t / 0.55)
    m.add(even(fade(np.stack([sub, sub], 1), 0.3, 0.004)), 0.004, 0.8)
    # The old recordings rumble on and on; let the blast be the loud part.
    t = np.arange(len(m.x)) / RATE
    m.x *= np.where(t < 0.25, 1, 0.12 + 0.88 * np.exp(-(t - 0.25) / 0.55))[:, None]
    x = room(m.x, 2.8, 3500, 0.15, 0.3, 0.05)
    # Weight below, less hiss above.
    x = x + band(x, 0, 90) * 0.7
    return finish(band(x, 0, 7500, 1), 2.0, 1.8)


def punch(src):
    m = Mix(1.7)
    # Rushing in: a cymbal backwards, and air. It lands as the zoom does.
    lands = 0.14
    rush = onset(load(src / "vsco/cymbal-crash1_ff_rr2.wav"))[:int(0.3 * RATE)][::-1][-int(lands * RATE):]
    m.add(even(fade(rush, 0.004, 0.05)), 0, 0.5)
    n = int(lands * RATE)
    air = band(rng.standard_normal((n, 2)), 300, 3500) * (np.linspace(0, 1, n) ** 1.5)[:, None]
    m.add(even(fade(air, 0.01)), 0, 0.55)
    drum = onset(load(src / "vsco/BDrumNewhit_v7_rr1_Sum.wav"))
    m.add(even(fade(drum[:int(1.4 * RATE)], 0.8)), lands, 1.0)
    m.add(even(fade(resample(drum, 1.5)[:int(0.6 * RATE)], 0.4)), lands, 0.5)
    m.add(even(fade(onset(load(src / "vsco/Timpani2_Hit_v4_rr1_Sum.wav"))[:int(0.8 * RATE)], 0.6)), lands, 0.35)
    m.add(even(fade(band(onset(load(src / "ia/boom3.wav", 0, 3)), 0, 2500)[:int(0.7 * RATE)], 0.55)), lands, 0.5)
    return finish(room(m.x, 0.8, 5000, 0.3, 0.25), 2.2, 0.5)


def poppers_and_kids(src):
    m = Mix(3.6)
    # Two takes of the same kids, and copies a little bigger and smaller, so
    # a handful of them sounds like a whole party.
    takes = [onset(load(src / "ia/yeah.wav", 0.0, 1.45)), onset(load(src / "ia/yeah.wav", 1.93, 1.6), 0.2)]
    for i, (take, speed, at, gain, pan) in enumerate([
        (0, 1.0, 0.16, 1.0, -0.35), (1, 1.0, 0.17, 1.0, 0.35), (0, 1.09, 0.2, 0.6, 0.75), (1, 1.07, 0.19, 0.6, -0.75),
        (1, 0.93, 0.21, 0.45, 0.1), (0, 0.95, 0.24, 0.4, -0.1),
    ]):
        m.add(even(fade(resample(takes[take], speed), 0.25)), at, gain, pan)
    # More of them, still going after the shout.
    more = band(load(src / "ia/cheer.wav", 1.2, 3.3), 250)
    m.add(even(fade(more, 1.5, 0.35)), 0.25, 0.5, -0.3)
    more = band(load(src / "ia/cheer.wav", 6.0, 3.3), 250)
    m.add(even(fade(resample(more, 1.05), 1.5, 0.35)), 0.25, 0.45, 0.4)
    kids = room(band(m.x, 180), 0.9, 6000, 0.4, 0.3)
    kids = np.tanh(kids / np.abs(kids).max() * 1.8)

    pops = Mix(3.6)
    bang = load(src / "ia/balloons.wav")
    hits = [2.9, 3.95, 5.65, 7.25]
    for i, (hit, at, pan) in enumerate([(0, 0.0, -0.75), (2, 0.07, 0.75)]):
        p = bang[int(hits[hit] * RATE):int((hits[hit] + 0.55) * RATE)]
        p = fade(onset(p, 0.25), 0.3)
        # A popper is a balloon with more air behind it.
        pops.add(p / np.abs(p).max(), at, 0.8, pan)
        low = resample(p, 0.55)
        pops.add(low / np.abs(low).max(), at, 0.6, pan)
        # The paper going out.
        n = int(0.5 * RATE)
        air = band(rng.standard_normal((n, 2)), 1200, 7000) * (np.exp(-np.arange(n) / RATE / 0.09) * np.minimum(1, np.arange(n) / 700))[:, None]
        pops.add(air / np.abs(air).max(), at + 0.004, 0.22, pan)
    # And fluttering down.
    for _ in range(260):
        n = int(rng.uniform(0.004, 0.016) * RATE)
        flick = band(rng.standard_normal((2048, 2)), 2500, 9000)[:n] * np.hanning(n)[:, None]
        pops.add(flick, rng.uniform(0.3, 2.8), rng.uniform(0.002, 0.012), rng.uniform(-1, 1))
    x = kids * 0.62 + room(pops.x, 0.7, 7000, 0.4, 0.25)
    return finish(x, 1.3, 0.8)


NOTE = {"C": 0, "C#": 1, "D": 2, "D#": 3, "E": 4, "F": 5, "F#": 6, "G": 7, "G#": 8, "A": 9, "A#": 10, "B": 11}


def orchestra(src):
    folder = src / "vsco"

    def note(pattern, midi, seconds=None, release=0.12):
        """`midi` from the nearest recording of the instrument."""
        found = []
        for f in folder.glob(pattern):
            name = re.search(r"_([A-G]#?)(\d)_", f.name)
            # This library calls middle C "C3".
            found.append((abs(NOTE[name[1]] + 12 * (int(name[2]) + 2) - midi), f.name, NOTE[name[1]] + 12 * (int(name[2]) + 2)))
        found.sort()
        _, name, root = found[0]
        x = onset(resample(load(folder / name), 2 ** ((midi - root) / 12)), 0.08)
        if seconds:
            x = fade(x[:int((seconds + release) * RATE)], release)
        return even(x)

    m = Mix(4.4)
    late = lambda: float(rng.uniform(0, 0.012))  # nobody is exactly together
    times = [0.0, 0.3, 0.6]
    for hit in (0, 1):
        at, rr, g = times[hit], f"rr{hit + 1}", (0.8, 0.9)[hit]
        for pattern, notes, gain, pan in [
            ("BKCtbss_Spic_*" + rr + ".wav", [36, 24], 0.9, 0.5), ("spic_*" + rr.upper() + ".wav", [36, 43, 48], 0.8, 0.45),
            ("VlnEns_Spic_*" + rr + ".wav", [55, 67, 72, 75, 79], 0.5, -0.5), ("tenortbn_stac_*" + rr + ".wav", [36, 43, 48, 51], 0.95, 0.3),
            ("Tuba3_stac_*" + rr + "_Sum.wav", [36, 24], 0.9, 0.35), ("MOHorn_stac_*" + rr + ".wav", [55, 60, 63], 0.8, -0.3),
            ("Sum_SHTrumpet_stac_*" + rr + ".wav", [60, 63, 67, 72], 0.5, 0.1),
        ]:
            for n in notes:
                m.add(note(pattern, n, 0.2, 0.12), at + late(), gain * g * 0.55, pan)
    # F sharp diminished, from the bottom of the basses to the top of the violins.
    hold = 1.75
    for pattern, notes, gain, pan in [
        ("BKCtbss_SusVib_*.wav", [30], 0.9, 0.5), ("susvib_*.wav", [42, 48], 1.0, 0.45), ("VlnEns_susVib_*.wav", [66, 69, 72, 75, 78], 0.6, -0.5),
        ("tenortbn_sus_*.wav", [42, 45, 48, 51], 1.1, 0.3), ("Tuba3_sus_*.wav", [30, 42], 0.6, 0.35), ("MOHorn_sus_*.wav", [54, 57, 60, 63], 1.0, -0.3),
        ("Sum_SHTrumpet_sus_*.wav", [63, 66, 69, 72], 0.6, 0.1),
    ]:
        for n in notes:
            x = note(pattern, n, hold, 0.35)
            # Hit hard, drop back, then swell to the end.
            t = np.arange(len(x)) / RATE
            swell = np.where(t < 0.12, 1, 0.55 + 0.45 * np.exp(-(t - 0.12) / 0.15)) + 0.6 * np.clip((t - 0.5) / 1.2, 0, 1) ** 1.5
            m.add(x * swell[:, None], times[2] + late(), gain * 0.6, pan)
            # A second desk, very slightly out of tune with the first.
            m.add(resample(x, 1.0035) * 0.7, times[2] + 0.017 + late(), gain * 0.4, -pan)
    # The strings keep bowing, fast and hard, all the way through it: without
    # that a held chord sounds like an organ.
    bows = np.arange(times[2] + 0.13, times[2] + hold, 0.085)
    for i, at in enumerate(bows):
        rr, grow = f"rr{i % 2 + 1}", 0.55 + 0.6 * i / len(bows)
        for pattern, notes, gain, pan in [
            ("VlnEns_Spic_*" + rr + ".wav", [66, 72, 75, 78, 81], 0.75, -0.5), ("spic_*" + rr.upper() + ".wav", [42, 48, 54], 0.7, 0.45),
            ("BKCtbss_Spic_*" + rr + ".wav", [30], 0.6, 0.5),
        ]:
            for n in notes:
                m.add(note(pattern, n, 0.12, 0.1), at + late(), gain * grow * float(rng.uniform(0.8, 1.1)) * 0.6, pan)
    drum = lambda name, seconds: fade(onset(load(folder / name))[:int(seconds * RATE)], seconds * 0.5)
    for i, at in enumerate(times):
        big = i == 2
        m.add(even(resample(drum("BDrumNewhit_v7_rr1_Sum.wav", 2), 0.9)), at, 2.4 if big else 1.6)
        m.add(even(drum(f"Timpani2_Hit_v4_rr{i % 2 + 1}_Sum.wav", 1.6)), at, 1.9 if big else 1.6, -0.15)
    m.add(even(drum("Timpani4_Hit_v4_rr1_Sum.wav", 1.6)), times[2], 1.4, 0.15)
    m.add(even(fade(load(folder / "Timpani3_Roll_v5_rr1_Sum.wav", 0.5, 1.7), 0.25, 0.4)), times[2] + 0.1, 0.6)
    m.add(even(drum("cymbal-crash1_ff_rr2.wav", 3.2)), times[2], 0.75, -0.2)
    m.add(even(drum("gongHit_fff.wav", 3.7)), times[2], 0.8, 0.2)
    x = room(m.x, 2.7, 7500, 0.4, 0.4, 0.022)
    # A little more bite and air.
    x = x + band(x, 1800) * 0.5
    return finish(x, 1.6, 1.2)


def loudness(path):
    """The loudest 400 ms, in LUFS."""
    out = subprocess.run(["ffmpeg", "-hide_banner", "-i", str(path), "-af", "ebur128", "-f", "null", "-"], capture_output=True, text=True).stderr
    return max(float(v) for v in re.findall(r"M:\s*(-?[\d.]+)", out))


def save(name, x, target, out):
    """At `target` LUFS, or as near as it gets without clipping."""
    wav = out / f"{name}.wav"

    def write(y):
        subprocess.run(["ffmpeg", "-v", "error", "-y", "-f", "f32le", "-ar", str(RATE), "-ac", "2", "-i", "-", "-c:a", "pcm_s24le", str(wav)],
                       input=y.astype(np.float32).tobytes(), check=True)

    x = x * 0.5
    write(x)
    gain = 10 ** ((target - loudness(wav)) / 20)
    x = x * min(gain, 0.89 / np.abs(x).max())
    write(x)
    subprocess.run(["afconvert", str(wav), str(out / f"{name}.m4a"), "-f", "m4af", "-d", "aac", "-b", "192000", "-q", "127"], check=True)
    print(f"{name}: {len(x) / RATE:.1f} s, {loudness(wav):.1f} LUFS, peak {np.abs(x).max():.2f}")
    wav.unlink() if "--keep-wav" not in sys.argv else None


if __name__ == "__main__":
    src = pathlib.Path(sys.argv[1])
    out = pathlib.Path(sys.argv[2]) if len(sys.argv) > 2 and not sys.argv[2].startswith("--") else pathlib.Path(__file__).parent.parent / "Support/Sounds"
    save("shake", bomb(src), -7.0, out)
    save("punchIn", punch(src), -11.0, out)
    save("confetti", poppers_and_kids(src), -9.5, out)
    save("dramatic", orchestra(src), -7.5, out)
