"""给萤讯生成 6 条新提示音（全部现场合成，无版权素材）。

通知音 x2、发送音 x2（wav，单声道 44.1k/16bit）
来电铃声 x2（先出 wav，再用 ffmpeg 转成 mp3，和现有的 ring_*.mp3 一致）
"""

import os
import subprocess
import wave

import numpy as np

SR = 44100
OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "sounds_new")
os.makedirs(OUT, exist_ok=True)


# ---------------------------------------------------------------- 基础工具


def t_axis(sec):
    return np.arange(int(SR * sec)) / SR


def note(name):
    """音名 -> 频率，例如 'E6' 'B5' 'F#4'。"""
    names = {
        "C": -9,
        "C#": -8,
        "D": -7,
        "D#": -6,
        "E": -5,
        "F": -4,
        "F#": -3,
        "G": -2,
        "G#": -1,
        "A": 0,
        "A#": 1,
        "B": 2,
    }
    base = names[name[:-1]]
    octave = int(name[-1])
    semis = base + (octave - 4) * 12
    return 440.0 * 2 ** (semis / 12)


def env_exp(n, attack=0.004, tau=0.2, release=0.02):
    """指数衰减包络，带极短的起音和收尾，避免咔哒声。"""
    t = np.arange(n) / SR
    e = np.exp(-t / tau)
    a = int(SR * attack)
    if a > 1:
        e[:a] *= np.linspace(0, 1, a)
    r = int(SR * release)
    if r > 1:
        e[-r:] *= np.linspace(1, 0, r)
    return e


def place(buf, sig, at):
    """把一段声音叠到缓冲区上。"""
    i = int(SR * at)
    if i >= len(buf):
        return
    n = min(len(sig), len(buf) - i)
    buf[i : i + n] += sig[:n]


def bell(freq, dur, tau=0.25, partials=((1, 1.0), (2.01, 0.34), (3.0, 0.12), (4.2, 0.06))):
    """金属/玻璃味的钟声：非整数泛音让它听起来更亮。"""
    t = t_axis(dur)
    s = np.zeros_like(t)
    for ratio, amp in partials:
        s += amp * np.sin(2 * np.pi * freq * ratio * t) * np.exp(-t / (tau / ratio**0.6))
    a = int(SR * 0.003)
    s[:a] *= np.linspace(0, 1, a)
    return s


def musicbox(freq, dur, tau=0.45):
    """八音盒：基音 + 两个泛音，衰减快、尾巴干净。"""
    t = t_axis(dur)
    s = (
        np.sin(2 * np.pi * freq * t)
        + 0.42 * np.sin(2 * np.pi * freq * 2 * t) * np.exp(-t / (tau * 0.45))
        + 0.18 * np.sin(2 * np.pi * freq * 3.02 * t) * np.exp(-t / (tau * 0.3))
    )
    e = np.exp(-t / tau)
    a = int(SR * 0.002)
    s[:a] *= np.linspace(0, 1, a)
    return s * e


def marimba(freq, dur, tau=0.3):
    t = t_axis(dur)
    s = np.sin(2 * np.pi * freq * t) + 0.3 * np.sin(2 * np.pi * freq * 4 * t) * np.exp(-t / 0.05)
    e = np.exp(-t / tau)
    a = int(SR * 0.002)
    s[:a] *= np.linspace(0, 1, a)
    return s * e


def pad(freq, dur, detune=0.0035, attack=0.25, release=0.6):
    """柔和的弦垫：三个略微失谐的正弦叠在一起。"""
    t = t_axis(dur)
    s = np.zeros_like(t)
    for k in (-1, 0, 1):
        s += np.sin(2 * np.pi * freq * (1 + k * detune) * t + k * 0.7)
    s /= 3
    n = len(s)
    a = int(SR * attack)
    r = int(SR * release)
    e = np.ones(n)
    if a > 1:
        e[:a] = 0.5 - 0.5 * np.cos(np.linspace(0, np.pi, a))
    if r > 1:
        e[-r:] *= 0.5 + 0.5 * np.cos(np.linspace(0, np.pi, r))
    return s * e


def echo(sig, delay=0.13, fb=0.28, taps=3):
    out = sig.copy()
    for i in range(1, taps + 1):
        d = int(SR * delay * i)
        if d >= len(out):
            break
        out[d:] += sig[: len(out) - d] * fb**i
    return out


def lowpass(sig, cutoff):
    """一段极简的一阶低通，用来磨掉高频毛刺。"""
    a = np.exp(-2 * np.pi * cutoff / SR)
    y = np.zeros_like(sig)
    acc = 0.0
    for i, x in enumerate(sig):
        acc = a * acc + (1 - a) * x
        y[i] = acc
    return y


def finish(sig, rms_db=-18.0, ceiling=0.8):
    """按目标响度归一：先对齐 RMS，再压峰，保证和现有那几条听起来一样响。"""
    sig = sig - np.mean(sig)
    rms = np.sqrt(np.mean(sig**2)) or 1e-9
    sig = sig * (10 ** (rms_db / 20) / rms)
    peak = np.max(np.abs(sig))
    if peak > ceiling:
        sig = sig / peak * ceiling
    return sig


def write_wav(path, sig):
    data = (np.clip(sig, -1, 1) * 32767).astype("<i2")
    with wave.open(path, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(SR)
        w.writeframes(data.tobytes())
    print("wav", path, round(len(sig) / SR, 2), "s")


# ---------------------------------------------------------------- 通知音


def notif_yingguang():
    """「萤光」：E6 起，紧接一个更高的玻璃泛音，尾巴带一点点空气声。"""
    dur = 0.95
    buf = np.zeros(int(SR * dur))
    place(buf, bell(note("E6"), 0.7, tau=0.28) * 0.85, 0.0)
    place(buf, bell(note("B6"), 0.6, tau=0.22) * 0.55, 0.075)
    place(buf, bell(note("E7"), 0.35, tau=0.12) * 0.16, 0.15)
    buf = echo(buf, delay=0.11, fb=0.22, taps=2)
    return finish(buf, rms_db=-18.0)


def notif_yelu():
    """「夜露」：B5-E6-A6 三下木琴，向下收，安静但听得清。"""
    dur = 1.0
    buf = np.zeros(int(SR * dur))
    place(buf, marimba(note("B5"), 0.5, tau=0.26) * 0.8, 0.0)
    place(buf, marimba(note("E6"), 0.5, tau=0.24) * 0.72, 0.11)
    place(buf, marimba(note("A5"), 0.6, tau=0.3) * 0.6, 0.24)
    buf = echo(buf, delay=0.16, fb=0.2, taps=2)
    return finish(buf, rms_db=-18.0)


# ---------------------------------------------------------------- 发送音


def send_ruanding():
    """「软叮」：极短的一声，像指尖碰到玻璃杯。"""
    dur = 0.17
    buf = np.zeros(int(SR * dur))
    place(buf, bell(note("A6"), 0.16, tau=0.06, partials=((1, 1.0), (2.02, 0.22))) * 0.9, 0.0)
    return finish(buf, rms_db=-18.0)


def send_duanming():
    """「短鸣」：由低往上滑的一小段气声，不抢注意力。"""
    dur = 0.16
    t = t_axis(dur)
    f = np.linspace(880, 1420, len(t))
    phase = 2 * np.pi * np.cumsum(f) / SR
    s = np.sin(phase) * env_exp(len(t), attack=0.004, tau=0.045)
    s += 0.2 * np.sin(2 * phase) * env_exp(len(t), attack=0.004, tau=0.03)
    return finish(s, rms_db=-18.5)


# ---------------------------------------------------------------- 来电铃声


def ring_musicbox():
    """「八音盒」：3/4 拍的小圆舞曲，16 秒一循环。"""
    beat = 0.42
    total = 32 * beat  # 32 拍 ≈ 13.4 秒
    buf = np.zeros(int(SR * (total + 1.2)))
    # F 大调：主歌 -> 抬一点 -> 落回来
    melody = [
        ("F5", 2), ("A5", 1), ("C6", 2), ("A5", 1),
        ("G5", 2), ("A5", 1), ("F5", 3),
        ("D5", 2), ("F5", 1), ("A5", 2), ("G5", 1),
        ("F5", 3), (None, 1),
        ("C6", 2), ("A5", 1), ("F5", 2), ("G5", 1),
        ("A5", 2), ("C6", 1), ("D6", 3),
        ("C6", 2), ("A5", 1), ("G5", 2), ("F5", 1),
        ("F5", 3),
    ]
    pos = 0.0
    for nm, beats in melody:
        if nm is not None:
            place(buf, musicbox(note(nm), 1.1, tau=0.5) * 0.55, pos)
            # 低八度轻轻托一下，听起来更像八音盒
            place(buf, musicbox(note(nm) / 2, 0.8, tau=0.32) * 0.18, pos)
        pos += beats * beat
    # 每小节一个低音
    for i, nm in enumerate(["F3", "C3", "D3", "F3", "C3", "F3", "C3", "F3"]):
        place(buf, musicbox(note(nm), 1.0, tau=0.42) * 0.3, i * 4 * beat)
    buf = echo(buf, delay=0.19, fb=0.26, taps=3)
    return finish(buf[: int(SR * total)], rms_db=-19.0)


def ring_starry():
    """「星空」：慢一点的铺底和弦 + 上方零星的亮点音。"""
    beat = 0.62
    total = 24 * beat  # ≈ 14.9 秒
    buf = np.zeros(int(SR * total))
    chords = [
        ("F3", "A3", "C4", "E4"),
        ("C3", "E3", "G3", "B3"),
        ("D3", "F3", "A3", "C4"),
        ("A#2", "D3", "F3", "A3"),
    ]
    for i, ch in enumerate(chords):
        at = i * 6 * beat
        for nm in ch:
            place(buf, pad(note(nm), 6 * beat + 1.2) * 0.16, at)
    # 一响起来就有东西，别让人以为没接通
    place(buf, bell(note("C6"), 1.6, tau=0.55) * 0.3, 0.0)
    # 上方亮音：E6 G6 C7 A6，像远远闪的星
    for i, nm in enumerate(["E6", "G6", "C7", "A6", "E6", "F6"]):
        place(buf, bell(note(nm), 1.4, tau=0.5) * 0.2, i * 4 * beat + 0.2)
    buf = lowpass(buf, 6000)
    buf = echo(buf, delay=0.42, fb=0.22, taps=3)
    return finish(buf, rms_db=-19.0)


# ---------------------------------------------------------------- 输出

if __name__ == "__main__":
    jobs = {
        "notif_yingguang.wav": notif_yingguang(),
        "notif_yelu.wav": notif_yelu(),
        "send_ruanding.wav": send_ruanding(),
        "send_duanming.wav": send_duanming(),
        "ring_musicbox.wav": ring_musicbox(),
        "ring_starry.wav": ring_starry(),
    }
    for name, sig in jobs.items():
        write_wav(os.path.join(OUT, name), sig)

    # 铃声转成 mp3，跟现有的 ring_*.mp3 保持一致
    for name in ("ring_musicbox", "ring_starry"):
        src = os.path.join(OUT, name + ".wav")
        dst = os.path.join(OUT, name + ".mp3")
        subprocess.run(
            ["ffmpeg", "-y", "-loglevel", "error", "-i", src, "-b:a", "112k", dst],
            check=True,
        )
        print("mp3", dst, os.path.getsize(dst), "bytes")