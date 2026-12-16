"""再单独生成 5 条来电铃声，各自独立成文件，互不混合。

统一：单声道 44.1k/16bit，先出 wav 再转 112k mp3（和现有 ring_*.mp3 一致），
响度对齐现有铃声（整段 mean_volume 约 -19 dB）。
"""

import os
import subprocess
import wave

import numpy as np

SR = 44100
HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "sounds_new")
os.makedirs(OUT, exist_ok=True)


# ---------------------------------------------------------------- 工具


def t_axis(sec):
    return np.arange(int(SR * sec)) / SR


_NAMES = {
    "C": -9, "C#": -8, "D": -7, "D#": -6, "E": -5, "F": -4, "F#": -3,
    "G": -2, "G#": -1, "A": 0, "A#": 1, "B": 2,
}


def note(name):
    return 440.0 * 2 ** ((_NAMES[name[:-1]] + (int(name[-1]) - 4) * 12) / 12)


def place(buf, sig, at):
    i = int(SR * at)
    if i >= len(buf):
        return
    n = min(len(sig), len(buf) - i)
    buf[i : i + n] += sig[:n]


def deess(sig, cutoff):
    """一阶低通，用来磨掉合成器的毛刺。"""
    a = np.exp(-2 * np.pi * cutoff / SR)
    y = np.empty_like(sig)
    acc = 0.0
    for i, x in enumerate(sig):
        acc = a * acc + (1 - a) * x
        y[i] = acc
    return y


def finish(sig, rms_db=-19.0, ceiling=0.85):
    sig = sig - np.mean(sig)
    rms = np.sqrt(np.mean(sig**2)) or 1e-9
    sig = sig * (10 ** (rms_db / 20) / rms)
    peak = np.max(np.abs(sig))
    if peak > ceiling:
        sig = sig / peak * ceiling
    # 首尾各 3ms 淡入淡出，循环接缝不咔
    f = int(SR * 0.003)
    sig[:f] *= np.linspace(0, 1, f)
    sig[-f:] *= np.linspace(1, 0, f)
    return sig


def write(path, sig):
    data = (np.clip(sig, -1, 1) * 32767).astype("<i2")
    with wave.open(path, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(SR)
        w.writeframes(data.tobytes())
    print("wav", os.path.basename(path), round(len(sig) / SR, 2), "s")


# ---------------------------------------------------------------- 音色


def pluck(freq, dur, bright=0.55, tau=0.5):
    """拨弦（Karplus-Strong 味道）：短促激励 + 延迟反馈，听着像吉他/尤克里里。"""
    n = int(SR * dur)
    period = max(2, int(round(SR / freq)))
    buf = np.zeros(n)
    rng = np.random.default_rng(int(freq) % 99991)

    # 激励：一段带低通的噪声，越亮谐波越多
    exc_len = min(period * 2, n)
    exc = rng.normal(0, 1, exc_len)
    if bright < 0.9:
        exc = deess(exc, 900 + 6000 * bright)
    buf[:exc_len] += exc

    # 反馈环
    damp = 0.996 - 0.02 * (1 - bright)
    for i in range(period, n):
        buf[i] += damp * 0.5 * (buf[i - period] + buf[i - period + 1])
    e = np.exp(-np.arange(n) / (SR * tau * 0.35))
    out = buf * e
    a = int(SR * 0.002)
    out[:a] *= np.linspace(0, 1, a)
    return out / (np.max(np.abs(out)) or 1)


def saw(freq, dur, harmonics=9, tau=0.6, attack=0.004):
    """加法合成的锯齿味：限了谐波数，不会刺耳。"""
    t = t_axis(dur)
    s = np.zeros_like(t)
    for k in range(1, harmonics + 1):
        if freq * k > 16000:
            break
        s += np.sin(2 * np.pi * freq * k * t) / k
    e = np.exp(-t / tau)
    a = int(SR * attack)
    if a > 1:
        e[:a] *= np.linspace(0, 1, a)
    return s * e


def square(freq, dur, duty=0.5, tau=0.5):
    """方波味，谐波截到 7 次，8bit 但不至于吵。"""
    t = t_axis(dur)
    s = np.zeros_like(t)
    for k in range(1, 12):
        h = 2 * k - 1
        if freq * h > 12000:
            break
        s += np.sin(2 * np.pi * freq * h * t + (0 if duty == 0.5 else 0.3)) / h
    e = np.exp(-t / tau)
    a = int(SR * 0.003)
    s2 = s * e
    s2[:a] *= np.linspace(0, 1, a)
    return s2


def bell(freq, dur, tau=0.9, partials=((1, 1.0), (2.01, 0.3), (3.0, 0.12), (4.2, 0.05))):
    t = t_axis(dur)
    s = np.zeros_like(t)
    for r, a in partials:
        s += a * np.sin(2 * np.pi * freq * r * t) * np.exp(-t / (tau / r**0.6))
    f = int(SR * 0.003)
    s[:f] *= np.linspace(0, 1, f)
    return s


def kick(dur=0.22):
    t = t_axis(dur)
    f = 110 * np.exp(-t / 0.045) + 48
    phase = 2 * np.pi * np.cumsum(f) / SR
    return np.sin(phase) * np.exp(-t / 0.08)


def hat(dur=0.06):
    n = int(SR * dur)
    rng = np.random.default_rng(7)
    s = rng.normal(0, 1, n) * np.exp(-np.arange(n) / (SR * 0.012))
    return deess(s, 7000)


def echo(sig, delay=0.18, fb=0.25, taps=3):
    out = sig.copy()
    for i in range(1, taps + 1):
        d = int(SR * delay * i)
        if d >= len(out):
            break
        out[d:] += sig[: len(out) - d] * fb**i
    return out


def pad(freq, dur, detune=0.004, attack=0.3, release=0.7):
    t = t_axis(dur)
    s = np.zeros_like(t)
    for k in (-1, 0, 1):
        s += np.sin(2 * np.pi * freq * (1 + k * detune) * t + k * 0.8)
    s /= 3
    n = len(s)
    e = np.ones(n)
    a, r = int(SR * attack), int(SR * release)
    if a > 1:
        e[:a] = 0.5 - 0.5 * np.cos(np.linspace(0, np.pi, a))
    if r > 1:
        e[-r:] *= 0.5 + 0.5 * np.cos(np.linspace(0, np.pi, r))
    return s * e


# ---------------------------------------------------------------- 五条铃声


def ring_morning():
    """「晨光」：尤克里里式的扫弦分解，C-G-Am-F，明亮、起床友好。"""
    beat = 0.5
    bars = [("C4", ["C4", "E4", "G4", "C5"]), ("G3", ["G3", "B3", "D4", "G4"]),
            ("A3", ["A3", "C4", "E4", "A4"]), ("F3", ["F3", "A3", "C4", "F4"])]
    total = 8 * 4 * beat
    buf = np.zeros(int(SR * (total + 1.5)))
    for b in range(8):
        root, tones = bars[b % 4]
        at = b * 4 * beat
        # 低音一小节一下
        place(buf, pluck(note(root) / 2, 1.4, bright=0.5, tau=0.8) * 0.30, at)
        # 八分音符分解
        pattern = [0, 1, 2, 3, 2, 1, 2, 3]
        for i, idx in enumerate(pattern):
            place(buf, pluck(note(tones[idx]), 0.9, bright=0.62, tau=0.55) * 0.52,
                  at + i * beat / 2)
    buf = echo(buf, delay=0.21, fb=0.2, taps=2)
    buf = deess(buf, 9000)
    return finish(buf[: int(SR * total)], rms_db=-19.0, ceiling=0.97)


def ring_signal():
    """「电波」：合成器琶音 + 轻四拍，节奏感强，吵一点但不炸。"""
    beat = 0.42
    total = 8 * 4 * beat
    buf = np.zeros(int(SR * (total + 0.6)))
    prog = [
        ("A2", ["A3", "C4", "E4", "A4"]),
        ("F2", ["F3", "A3", "C4", "F4"]),
        ("C3", ["C4", "E4", "G4", "C5"]),
        ("G2", ["G3", "B3", "D4", "G4"]),
    ]
    for b in range(8):
        root, tones = prog[b % 4]
        at = b * 4 * beat
        place(buf, saw(note(root), 1.8, harmonics=6, tau=1.2) * 0.30, at)
        for i in range(8):
            nm = tones[[0, 1, 2, 3, 2, 1, 3, 2][i]]
            place(buf, saw(note(nm) * 2, 0.5, harmonics=7, tau=0.16) * 0.16,
                  at + i * beat / 2)
        for k in range(4):
            place(buf, kick() * 0.5, at + k * beat)
            place(buf, hat() * 0.10, at + k * beat + beat / 2)
    buf = deess(buf, 8000)
    return finish(buf[: int(SR * total)], rms_db=-19.0)


def ring_chime():
    """「风铃」：一串稀疏的清音，间隔不规律，像风吹过来。"""
    total = 16.0
    buf = np.zeros(int(SR * (total + 0.2)))
    scale = ["A5", "C6", "D6", "E6", "G6", "A6", "C7"]
    rng = np.random.default_rng(2024)
    t0 = 0.0
    while t0 < total - 1.5:
        nm = scale[int(rng.integers(0, len(scale)))]
        amp = 0.28 + 0.22 * rng.random()
        place(buf, bell(note(nm), 3.0, tau=1.1) * amp, t0)
        # 偶发一下双音，像风铃互撞
        if rng.random() < 0.28:
            place(buf, bell(note(scale[int(rng.integers(0, len(scale)))]), 2.4, tau=0.9) * amp * 0.6,
                  t0 + 0.06 + rng.random() * 0.08)
        t0 += 0.42 + rng.random() * 0.75
    buf = echo(buf, delay=0.33, fb=0.22, taps=3)
    buf = deess(buf, 9500)
    return finish(buf[: int(SR * total)], rms_db=-19.0)


def ring_pixel():
    """「像素」：8bit 小方波旋律，跳脱可爱，适合白天。"""
    beat = 0.19
    melody = [
        ("C5", 2), ("E5", 2), ("G5", 2), ("E5", 2),
        ("A4", 2), ("C5", 2), ("E5", 4),
        ("F5", 2), ("E5", 2), ("D5", 2), ("C5", 2),
        ("G4", 4),
    ]
    total = sum(b for _, b in melody) * beat * 2
    buf = np.zeros(int(SR * (total + 0.4)))
    pos = 0.0
    for nm, d in melody:
        if nm is not None:
            place(buf, square(note(nm), d * beat * 2 + 0.12, tau=0.22) * 0.30, pos)
            place(buf, square(note(nm) / 2, d * beat * 2 + 0.10, tau=0.18) * 0.12, pos)
        pos += d * beat * 2
    # 一小段低音铺底，让它在手机上不那么干
    for i, nm in enumerate(["C3", "A2", "F2", "G2"]):
        place(buf, square(note(nm), 1.2, tau=0.5) * 0.10, i * 2.0)
    buf = deess(buf, 7500)
    return finish(buf[: int(SR * total)], rms_db=-19.0)


def ring_nocturne():
    """「夜曲」：钢琴味的慢分解，暗一点，晚上响不吓人。"""
    beat = 0.52
    chords = [
        ["A3", "C4", "E4", "A4"],
        ["F3", "A3", "C4", "F4"],
        ["C3", "E3", "G3", "C4"],
        ["G3", "B3", "D4", "G4"],
    ]
    total = 8 * 4 * beat
    buf = np.zeros(int(SR * (total + 1.6)))
    for b in range(8):
        ch = chords[b % 4]
        at = b * 4 * beat
        for nm in ch:
            place(buf, pad(note(nm) / 2, 4 * beat + 0.8) * 0.07, at)
        pattern = [0, 2, 1, 3, 2, 1, 3, 2]
        for i, idx in enumerate(pattern):
            place(buf, bell(note(ch[idx]) * 2, 1.6, tau=0.55,
                            partials=((1, 1.0), (2.0, 0.22), (3.01, 0.07))) * 0.24,
                  at + i * beat / 2)
    buf = echo(buf, delay=0.26, fb=0.26, taps=3)
    buf = deess(buf, 8500)
    return finish(buf[: int(SR * total)], rms_db=-19.0)


JOBS = {
    "ring_morning": ring_morning,
    "ring_signal": ring_signal,
    "ring_chime": ring_chime,
    "ring_pixel": ring_pixel,
    "ring_nocturne": ring_nocturne,
}

if __name__ == "__main__":
    for name, fn in JOBS.items():
        sig = fn()
        wav = os.path.join(OUT, name + ".wav")
        write(wav, sig)
        mp3 = os.path.join(OUT, name + ".mp3")
        subprocess.run(
            ["ffmpeg", "-y", "-loglevel", "error", "-i", wav, "-b:a", "112k", mp3],
            check=True,
        )
        print("mp3", os.path.basename(mp3), os.path.getsize(mp3), "bytes")