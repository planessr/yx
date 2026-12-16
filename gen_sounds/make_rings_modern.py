"""现代、有劲的来电铃声：四条，各自独立成文件。

全部现场合成（鼓组、808、超级锯齿、上升音效都是算出来的），
统一 44.1k/16bit 单声道，出 wav 再转 112k mp3，响度对齐现有铃声。
"""

import os
import subprocess
import wave

import numpy as np

SR = 44100
HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "sounds_new")
os.makedirs(OUT, exist_ok=True)

_NAMES = {
    "C": -9, "C#": -8, "D": -7, "D#": -6, "E": -5, "F": -4, "F#": -3,
    "G": -2, "G#": -1, "A": 0, "A#": 1, "B": 2,
}


def note(name):
    return 440.0 * 2 ** ((_NAMES[name[:-1]] + (int(name[-1]) - 4) * 12) / 12)


def t_axis(sec):
    return np.arange(int(SR * sec)) / SR


def place(buf, sig, at):
    i = int(SR * at)
    if i < 0 or i >= len(buf):
        return
    n = min(len(sig), len(buf) - i)
    buf[i : i + n] += sig[:n]


def lp(x, cutoff):
    """一阶低通；纯 numpy 写不动的长循环，只在短音上用。"""
    a = np.exp(-2 * np.pi * cutoff / SR)
    y = np.empty_like(x)
    acc = 0.0
    for i, v in enumerate(x):
        acc = a * acc + (1 - a) * v
        y[i] = acc
    return y


def lp_fast(x, cutoff):
    """用 FFT 做低通，长信号也能几毫秒算完。"""
    n = len(x)
    X = np.fft.rfft(x)
    f = np.fft.rfftfreq(n, 1 / SR)
    X *= 1 / (1 + (f / cutoff) ** 2)
    return np.fft.irfft(X, n)


def hp_fast(x, cutoff):
    return x - lp_fast(x, cutoff)


def norm(x):
    m = np.max(np.abs(x)) or 1.0
    return x / m


# ---------------------------------------------------------------- 鼓


def kick(dur=0.32, f0=130.0, f1=46.0, decay=0.11, click=0.5):
    t = t_axis(dur)
    f = f1 + (f0 - f1) * np.exp(-t / 0.028)
    body = np.sin(2 * np.pi * np.cumsum(f) / SR) * np.exp(-t / decay)
    n = int(SR * 0.006)
    rng = np.random.default_rng(11)
    ck = np.zeros_like(t)
    ck[:n] = hp_fast(rng.normal(0, 1, n), 2500) * np.linspace(1, 0, n)
    return norm(body + click * ck)


def snare(dur=0.22):
    t = t_axis(dur)
    rng = np.random.default_rng(12)
    n = rng.normal(0, 1, len(t))
    n = lp_fast(hp_fast(n, 900), 6500) * np.exp(-t / 0.055)
    body = np.sin(2 * np.pi * 185 * t) * np.exp(-t / 0.045) * 0.6
    return norm(n + body)


def clap(dur=0.26):
    t = t_axis(dur)
    rng = np.random.default_rng(13)
    out = np.zeros_like(t)
    for k, d in enumerate((0.0, 0.011, 0.022)):
        n = rng.normal(0, 1, len(t))
        n = lp_fast(hp_fast(n, 1100), 5200)
        e = np.zeros_like(t)
        i = int(SR * d)
        e[i:] = np.exp(-np.arange(len(t) - i) / (SR * (0.008 if k < 2 else 0.075)))
        out += n * e
    return norm(out)


def hat(dur=0.045, decay=0.012):
    t = t_axis(dur)
    rng = np.random.default_rng(14)
    n = hp_fast(rng.normal(0, 1, len(t)), 7500)
    return norm(n * np.exp(-t / decay))


def crash(dur=1.1):
    t = t_axis(dur)
    rng = np.random.default_rng(15)
    n = hp_fast(rng.normal(0, 1, len(t)), 4200)
    return norm(n * np.exp(-t / 0.35))


def impact(dur=1.0):
    """开场/落点用的低频冲击。"""
    t = t_axis(dur)
    f = 55 + 90 * np.exp(-t / 0.05)
    boom = np.sin(2 * np.pi * np.cumsum(f) / SR) * np.exp(-t / 0.32)
    rng = np.random.default_rng(16)
    air = lp_fast(rng.normal(0, 1, len(t)), 3000) * np.exp(-t / 0.18) * 0.35
    return norm(boom + air)


def riser(dur=1.2):
    """往上冲的噪声，接 drop 用。"""
    t = t_axis(dur)
    rng = np.random.default_rng(17)
    n = rng.normal(0, 1, len(t))
    # 用一个随时间抬升的低通，模拟越来越亮
    steps = 12
    out = np.zeros_like(n)
    seg = len(n) // steps
    for i in range(steps):
        c = 400 * (2 ** (i * 0.45))
        a, b = i * seg, (i + 1) * seg
        out[a:b] = lp_fast(n[a:b], c) * (i + 1) / steps
    sweep = np.sin(2 * np.pi * np.cumsum(np.linspace(200, 1800, len(t))) / SR) * 0.15
    return norm(out * np.linspace(0.15, 1, len(t)) + sweep)


# ---------------------------------------------------------------- 音高乐器


def super_saw(freq, dur, voices=5, spread=0.012, harmonics=9, tau=1.2):
    """超级锯齿：几个略微失谐的锯齿叠在一起，宽、亮、现代。"""
    t = t_axis(dur)
    out = np.zeros_like(t)
    rng = np.random.default_rng(int(freq) % 9973)
    for v in range(voices):
        det = 1 + (v - (voices - 1) / 2) * spread
        ph = rng.random() * 2 * np.pi
        for k in range(1, harmonics + 1):
            if freq * det * k > 15000:
                break
            out += np.sin(2 * np.pi * freq * det * k * t + ph * k) / (k**1.15)
    out /= voices
    e = np.exp(-t / tau)
    a = int(SR * 0.004)
    e[:a] *= np.linspace(0, 1, a)
    return out * e


def pluck_modern(freq, dur, tau=0.22, bright=6500):
    """现代 pluck：亮起音 + 快衰减，负责琶音那种“哒哒哒”。"""
    t = t_axis(dur)
    s = (
        np.sin(2 * np.pi * freq * t)
        + 0.5 * np.sin(2 * np.pi * freq * 2 * t)
        + 0.28 * np.sin(2 * np.pi * freq * 3 * t)
        + 0.16 * np.sin(2 * np.pi * freq * 5 * t)
    )
    e = np.exp(-t / tau) * (1 + 0.6 * np.exp(-t / 0.02))
    s = lp_fast(s * e, bright)
    a = int(SR * 0.002)
    s[:a] *= np.linspace(0, 1, a)
    return norm(s)


def bass808(freq, dur, glide=None, tau=0.55):
    """808：低频正弦，带一点饱和，尾巴长。"""
    t = t_axis(dur)
    f = np.full_like(t, freq)
    if glide:
        f = freq + (glide - freq) * np.exp(-t / 0.09)
    s = np.sin(2 * np.pi * np.cumsum(f) / SR)
    s = np.tanh(s * 1.8) * np.exp(-t / tau)
    a = int(SR * 0.004)
    s[:a] *= np.linspace(0, 1, a)
    return norm(s)


def reese(freq, dur, tau=1.4):
    """DnB 那种隆隆的贝斯：两个失谐锯齿 + 低通。"""
    t = t_axis(dur)
    s = np.zeros_like(t)
    for det in (0.994, 1.0, 1.007):
        for k in range(1, 7):
            s += np.sin(2 * np.pi * freq * det * k * t) / k
    s = lp_fast(s, 900)
    e = np.exp(-t / tau)
    a = int(SR * 0.01)
    e[:a] *= np.linspace(0, 1, a)
    return norm(s * e)


def sidechain(n, beat, depth=0.6):
    """跟着底鼓一起“抽气”，这是现代电子乐最明显的那个感觉。"""
    t = np.arange(n) / SR
    phase = (t % beat) / beat
    return 1 - depth * np.exp(-phase * 9)


# ---------------------------------------------------------------- 混音收尾


def soften(x, cutoff=9000, mix=0.45):
    """高频收一点，手机外放才不会全是沙沙声。"""
    return x * (1 - mix) + lp_fast(x, cutoff) * mix


def finish(sig, rms_db=-19.0, ceiling=0.95, glue=1.0):
    sig = sig - np.mean(sig)
    sig = np.tanh(sig / (np.max(np.abs(sig)) or 1) * glue) * 0.9
    sig = soften(sig)
    rms = np.sqrt(np.mean(sig**2)) or 1e-9
    sig = sig * (10 ** (rms_db / 20) / rms)
    peak = np.max(np.abs(sig))
    if peak > ceiling:
        sig = sig / peak * ceiling
    f = int(SR * 0.004)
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
    print("wav", os.path.basename(path), round(len(sig) / SR, 2), "s", "peak", round(np.abs(sig).max(), 2))


# ---------------------------------------------------------------- 四条铃声


def ring_neon():
    """「霓虹」：128 BPM 电音房，四拍底鼓 + 抽气和弦 + 亮琶音。"""
    bpm = 128
    beat = 60 / bpm
    bars = 8
    total = bars * 4 * beat
    buf = np.zeros(int(SR * (total + 0.6)))

    prog = [
        ("A2", ["A3", "C#4", "E4", "A4"]),
        ("F2", ["F3", "A3", "C4", "F4"]),
        ("C3", ["C4", "E4", "G4", "C5"]),
        ("G2", ["G3", "B3", "D4", "G4"]),
    ]
    place(buf, impact() * 0.55, 0.0)
    for b in range(bars):
        at = b * 4 * beat
        root, tones = prog[b % 4]
        # 底鼓 + 军鼓/拍手
        for k in range(4):
            place(buf, kick() * 0.95, at + k * beat)
        for k in (1, 3):
            place(buf, clap() * 0.34, at + k * beat)
            place(buf, snare() * 0.22, at + k * beat)
        # 反拍开镲
        for k in range(4):
            place(buf, hat(0.09, 0.05) * 0.10, at + k * beat + beat / 2)
            place(buf, hat() * 0.065, at + k * beat + beat * 0.75)
        # 抽气和弦
        for nm in tones:
            place(buf, super_saw(note(nm), 4 * beat, voices=5, harmonics=8, tau=6)
                  * 0.055, at)
        # 贝斯 8 分音符
        for k in range(8):
            place(buf, bass808(note(root), beat / 2 + 0.05, tau=0.16) * 0.34,
                  at + k * beat / 2)
        # 16 分琶音
        pat = [0, 1, 2, 3, 2, 1, 0, 2]
        for k in range(16):
            nm = tones[pat[k % 8]]
            place(buf, pluck_modern(note(nm) * 2, 0.3, tau=0.12) * 0.15,
                  at + k * beat / 4)

    # 最后一小节加一个上升，循环回去更有劲
    place(buf, riser(1.1) * 0.30, total - 1.15)
    out = buf[: int(SR * total)]
    return finish(out * sidechain(len(out), beat, 0.30), rms_db=-19.0)


def ring_trap():
    """「轨迹」：140 BPM 半拍陷阱，808 低音 + 密集镲 + 暗色和弦。"""
    bpm = 140
    beat = 60 / bpm
    bars = 8
    total = bars * 4 * beat
    buf = np.zeros(int(SR * (total + 0.6)))

    prog = [("F1", ["F3", "G#3", "C4"]), ("G#1", ["G#3", "C4", "D#4"]),
            ("D#1", ["D#3", "G3", "A#3"]), ("C1", ["C3", "D#3", "G3"])]
    place(buf, impact() * 0.5, 0.0)
    place(buf, crash() * 0.35, 0.0)
    for b in range(bars):
        at = b * 4 * beat
        root, tones = prog[b % 4]
        # 半拍：底鼓 1 和 3.5，军鼓在 3
        for pos in (0.0, 2.5):
            place(buf, kick(f0=140, f1=44) * 0.9, at + pos * beat)
        place(buf, snare() * 0.55, at + 2 * beat)
        place(buf, clap() * 0.30, at + 2 * beat)
        # 16 分镲，偶尔来一串 32 分
        for k in range(16):
            v = 0.075 if k % 2 else 0.045
            place(buf, hat() * v, at + k * beat / 4)
        for k in range(4):
            place(buf, hat(0.05, 0.01) * 0.05, at + 3 * beat + k * beat / 8)
        # 808 长音
        place(buf, bass808(note(root), 1.9 * beat, glide=note(root) * 0.5, tau=0.9) * 0.55, at)
        place(buf, bass808(note(root), 1.2 * beat, tau=0.5) * 0.42, at + 2.5 * beat)
        # 暗色和弦短打
        for nm in tones:
            place(buf, super_saw(note(nm), 0.9 * beat, voices=3, harmonics=6, tau=0.6)
                  * 0.13, at + 0.5 * beat)
        # 高音小旋律
        lead = ["C5", "D#5", "G5", "A#5", "G5", "D#5"]
        for k, nm in enumerate(lead):
            place(buf, pluck_modern(note(nm) * 2, 0.4, tau=0.10) * 0.13,
                  at + k * beat / 2)
    place(buf, riser(1.0) * 0.26, total - 1.05)
    return finish(buf[: int(SR * total)], rms_db=-19.0)


def ring_current():
    """「电流」：150 BPM 未来贝斯，粗和弦 + 拍手 + 上升落点。"""
    bpm = 150
    beat = 60 / bpm
    bars = 8
    total = bars * 4 * beat
    buf = np.zeros(int(SR * (total + 0.5)))

    prog = [
        ("D2", ["D4", "F4", "A4", "C5"]),
        ("A#1", ["A#3", "D4", "F4", "A4"]),
        ("F1", ["F3", "A3", "C4", "E4"]),
        ("C2", ["C4", "E4", "G4", "B4"]),
    ]
    place(buf, impact() * 0.6, 0.0)
    place(buf, crash(1.4) * 0.3, 0.0)
    for b in range(bars):
        at = b * 4 * beat
        root, tones = prog[b % 4]
        for k in range(4):
            place(buf, kick(f0=120, f1=42, decay=0.09) * 0.9, at + k * beat)
            if k in (1, 3):
                place(buf, clap() * 0.40, at + k * beat)
                place(buf, snare() * 0.18, at + k * beat)
            place(buf, hat(0.06, 0.02) * 0.13, at + k * beat + beat / 2)
        # 粗和弦：两拍一换，抽气更明显
        for nm in tones:
            place(buf, super_saw(note(nm), 2 * beat, voices=7, harmonics=9, tau=3)
                  * 0.058, at)
            place(buf, super_saw(note(nm) * 2, 2 * beat, voices=5, harmonics=7, tau=2)
                  * 0.026, at)
        for k in range(4):
            place(buf, bass808(note(root), beat * 0.9, tau=0.3) * 0.44, at + k * beat)
        # 和弦切碎的小点缀
        for k in range(8):
            nm = tones[(k * 3) % 4]
            place(buf, pluck_modern(note(nm) * 4, 0.2, tau=0.06) * 0.09,
                  at + k * beat / 2 + beat / 4)
    place(buf, riser(1.3) * 0.32, total - 1.35)
    out = buf[: int(SR * total)]
    return finish(out * sidechain(len(out), beat, 0.38), rms_db=-19.0)


def ring_sprint():
    """「冲刺」：174 BPM 鼓打贝斯，碎拍 + Reese 低音，速度感最强。"""
    bpm = 174
    beat = 60 / bpm
    bars = 8
    total = bars * 4 * beat
    buf = np.zeros(int(SR * (total + 0.5)))

    prog = ["E1", "G1", "A1", "B1"]
    place(buf, impact() * 0.55, 0.0)
    place(buf, crash() * 0.3, 0.0)
    for b in range(bars):
        at = b * 4 * beat
        root = prog[b % 4]
        # 碎拍：底鼓 1、3.75；军鼓 3、4.5
        for pos in (0.0, 1.5, 2.75):
            place(buf, kick(f0=135, f1=48, decay=0.08) * 0.85, at + pos * beat)
        for pos in (1.0, 3.0):
            place(buf, snare() * 0.5, at + pos * beat)
        for k in range(8):
            place(buf, hat(0.05, 0.015) * (0.085 if k % 2 else 0.055), at + k * beat / 2)
        for k in range(4):
            place(buf, hat(0.04, 0.008) * 0.035, at + 2 * beat + k * beat / 4)
        # Reese 低音，每半小节一次
        place(buf, reese(note(root), 1.8 * beat) * 0.34, at)
        place(buf, bass808(note(root), beat, tau=0.25) * 0.30, at + 2 * beat)
        # 16 分琶音，速度快感来源
        tones = [note(root) * 4, note(root) * 6, note(root) * 8, note(root) * 12]
        for k in range(16):
            place(buf, pluck_modern(tones[k % 4], 0.12, tau=0.05, bright=9000)
                  * 0.11, at + k * beat / 4)
        # 每两小节一个和声铺垫
        if b % 2 == 0:
            for nm in ("E3", "B3", "D4"):
                place(buf, super_saw(note(nm), 8 * beat, voices=4, harmonics=7, tau=4)
                      * 0.055, at)
    place(buf, riser(0.9) * 0.24, total - 0.95)
    return finish(buf[: int(SR * total)], rms_db=-19.0)


JOBS = {
    "ring_neon": ring_neon,
    "ring_trap": ring_trap,
    "ring_current": ring_current,
    "ring_sprint": ring_sprint,
}

if __name__ == "__main__":
    for name, fn in JOBS.items():
        sig = fn()
        wav = os.path.join(OUT, name + ".wav")
        write(wav, sig)
        mp3 = os.path.join(OUT, name + ".mp3")
        subprocess.run(
            ["ffmpeg", "-y", "-loglevel", "error", "-i", wav, "-b:a", "128k", mp3],
            check=True,
        )
        print("mp3", os.path.basename(mp3), os.path.getsize(mp3), "bytes")