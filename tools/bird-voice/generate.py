#!/usr/bin/env python3
"""Synthesizes the bird's voice: Catbird's interface and notification sounds.

Every sound in the app comes from this one quiet voice, modeled on a Gray
Catbird's "sub-song" — the soft, warm warbles and gentle mews the bird makes
up close near the nest rather than its loud broadcast calls.

A syllable is a rounded, feathered peep: a gentle S-curved pitch glide with a
tiny tuned breath onset, harmonics that bloom briefly and melt into velvety
sine, a low-passed warmth cushion, and a fast decay. Sounds differ in how many
syllables they have and which way the pitch moves:

    up      something you did went out     (like, follow, send, publish)
    down    something arrived              (incoming message)
    repeat  something was passed along     (repost)
    mew     new posts arrived              (pull-to-refresh)

All in-app sounds sit quietly around -17.5 dBFS (message received slightly
quieter at -19.0 dBFS, refresh mew at -17.0 dBFS) and stay under 0.33 s.
Pitches come from one D major pentatonic scale in a warm register (A4-B5) so
overlapping sounds agree and phone speakers never sound shrill.

Push notifications use the same calls raised to -11.0 dBFS (NOTIFICATION_SOUNDS):
warm mid-band body carries from a pocket without stinging on a phone speaker.

Usage (standard library only, deterministic output):

    python3 tools/bird-voice/generate.py            # writes Catbird/Resources/Sounds
    python3 tools/bird-voice/generate.py <out-dir>

Edit the SOUNDS table and re-run; never hand-edit the .wav files.
Playback and the moment-to-sound mapping live in
Catbird/Core/Utilities/BirdVoice.swift and Catbird/Core/UI/Kit/CatbirdFeedback.swift.
The notification sounds are named in Catbird/Core/Settings/PushNotificationSound.swift
and, for pushes the gateway words itself, in nest `catbird/src/services/push/apns.rs`.
"""

import math
import os
import random
import struct
import sys
import wave

RATE = 44_100
IN_APP_PEAK_DB = -17.5
NOTIFICATION_PEAK_DB = -11.0

# D major pentatonic in the bird's warm sub-song register.
D4, E4, FS4, A4, B4 = 293.66, 329.63, 369.99, 440.00, 493.88
D5, E5, FS5, A5, B5 = 587.33, 659.26, 739.99, 880.00, 987.77
D6 = 1174.66


def biquad_lowpass(samples, cutoff_hz, q=0.7071):
    """2-pole low-pass filter (-12 dB/oct) for warm speaker roll-off."""
    w0 = 2.0 * math.pi * cutoff_hz / RATE
    cos_w0 = math.cos(w0)
    alpha = math.sin(w0) / (2.0 * q)
    a0 = 1.0 + alpha
    b0 = ((1.0 - cos_w0) * 0.5) / a0
    b1 = (1.0 - cos_w0) / a0
    b2 = b0
    a1 = (-2.0 * cos_w0) / a0
    a2 = (1.0 - alpha) / a0

    out = []
    x1 = x2 = y1 = y2 = 0.0
    for x in samples:
        y = b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
        x2, x1 = x1, x
        y2, y1 = y1, y
        out.append(y)
    return out


def biquad_bandpass(samples, center_hz, q=2.5):
    """2-pole bandpass filter for feathered breath onsets and vocal formants."""
    w0 = 2.0 * math.pi * center_hz / RATE
    cos_w0 = math.cos(w0)
    alpha = math.sin(w0) / (2.0 * q)
    a0 = 1.0 + alpha
    b0 = alpha / a0
    b2 = -alpha / a0
    a1 = (-2.0 * cos_w0) / a0
    a2 = (1.0 - alpha) / a0

    out = []
    x1 = x2 = y1 = y2 = 0.0
    for x in samples:
        y = b0 * x + b2 * x2 - a1 * y1 - a2 * y2
        x2, x1 = x1, x
        y2, y1 = y1, y
        out.append(y)
    return out


def biquad_highpass(samples, cutoff_hz, q=0.7071):
    """2-pole high-pass filter to clear DC offset and sub-rumble."""
    w0 = 2.0 * math.pi * cutoff_hz / RATE
    cos_w0 = math.cos(w0)
    alpha = math.sin(w0) / (2.0 * q)
    a0 = 1.0 + alpha
    b0 = ((1.0 + cos_w0) * 0.5) / a0
    b1 = -(1.0 + cos_w0) / a0
    b2 = b0
    a1 = (-2.0 * cos_w0) / a0
    a2 = (1.0 - alpha) / a0

    out = []
    x1 = x2 = y1 = y2 = 0.0
    for x in samples:
        y = b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
        x2, x1 = x1, x
        y2, y1 = y1, y
        out.append(y)
    return out


def mix_at(tracks):
    """Mixes a list of (start_seconds, samples) tracks into one mono buffer."""
    total = 0
    for start_s, part in tracks:
        total = max(total, int(round(start_s * RATE)) + len(part))
    buf = [0.0] * total
    for start_s, part in tracks:
        off = int(round(start_s * RATE))
        for i, v in enumerate(part):
            buf[off + i] += v
    return buf


def add_micro_cushion(
    samples,
    taps=((0.009, 0.14), (0.019, 0.065), (0.030, 0.025)),
    lpf_hz=1350.0,
):
    """Subtle low-passed early reflections so calls feel cushioned, not buzzer-dry."""
    pad = int(round((max(t for t, _ in taps) + 0.016) * RATE))
    dry = samples + [0.0] * pad
    wet = [0.0] * len(dry)
    for delay_s, amp in taps:
        d = int(round(delay_s * RATE))
        for i, v in enumerate(samples):
            wet[i + d] += v * amp
    wet = biquad_lowpass(wet, lpf_hz, q=0.65)
    return [dry[i] + wet[i] for i in range(len(dry))]


def soft_fade_edges(samples, fade_out_ms=20.0):
    """Smooth raised-cosine fade at the tail to prevent boundary clicks."""
    n = len(samples)
    fade = min(int(round(fade_out_ms * 0.001 * RATE)), n)
    out = list(samples)
    for k in range(fade):
        w = 0.5 + 0.5 * math.cos(math.pi * k / max(fade - 1, 1))
        out[n - fade + k] *= w
    return out


def normalize_peak_db(samples, target_db):
    """Scales samples so their absolute peak lands at target_db dBFS."""
    peak = max((abs(s) for s in samples), default=0.0)
    if peak < 1e-9:
        return list(samples)
    scale = (10.0 ** (target_db / 20.0)) / peak
    return [s * scale for s in samples]


def syllable(
    start_hz,
    end_hz,
    seconds,
    gain=1.0,
    peak_pos=0.26,
    breath=0.055,
    h2=0.18,
    tail_settle=0.985,
    seed=1,
):
    """One soft sub-song peep: bell swell, S-curved glide, and feathered breath."""
    count = int(round(seconds * RATE))
    rng = random.Random(seed)
    voice = []
    noise_raw = []
    phase = 0.0

    for i in range(count):
        p = i / max(count - 1, 1)
        t = i / RATE
        s_curve = p * p * (3.0 - 2.0 * p)
        glide = s_curve ** 0.78
        hz = start_hz * ((end_hz / start_hz) ** glide)
        if p > 0.65:
            tail_u = (p - 0.65) / 0.35
            hz *= 1.0 - (1.0 - tail_settle) * (tail_u * tail_u)
        hz *= 1.0 + 0.0035 * math.sin(2.0 * math.pi * 24.0 * t)
        phase += 2.0 * math.pi * hz / RATE

        # Harmonics bloom on the onset then melt into pure sine.
        h2_dyn = h2 * math.exp(-t / (seconds * 0.28))
        h3_dyn = (h2 * 0.22) * math.exp(-t / (seconds * 0.16))
        tone = math.sin(phase) + h2_dyn * math.sin(2.0 * phase) + h3_dyn * math.sin(3.0 * phase)

        if p < peak_pos:
            u = p / max(peak_pos, 1e-6)
            env = 0.5 - 0.5 * math.cos(math.pi * u)
        else:
            u = (p - peak_pos) / max(1.0 - peak_pos, 1e-6)
            env = (0.5 + 0.5 * math.cos(math.pi * u)) ** 1.35

        voice.append(gain * env * tone)
        b_env = math.exp(-((p - 0.08) / 0.09) ** 2) * (
            0.5 - 0.5 * math.cos(math.pi * min(p / 0.08, 1.0))
        )
        noise_raw.append((rng.random() * 2.0 - 1.0) * b_env)

    mid_hz = min(math.sqrt(start_hz * end_hz) * 1.15, 1900.0)
    breath_sig = biquad_bandpass(noise_raw, mid_hz, q=3.2)
    breath_peak = max((abs(x) for x in breath_sig), default=0.0)
    if breath_peak > 1e-9:
        b_scale = (gain * breath) / breath_peak
        return [voice[i] + breath_sig[i] * b_scale for i in range(count)]
    return voice


def chirrup(seconds=0.118, gain=1.0, seed=51):
    """Single-phase curious chirrup: shy grace-scoop into a warm rising peep."""
    count = int(round(seconds * RATE))
    rng = random.Random(seed)
    voice = []
    noise_raw = []
    phase = 0.0

    for i in range(count):
        p = i / max(count - 1, 1)
        t = i / RATE
        if p < 0.28:
            u = p / 0.28
            hz = D5 * ((FS5 / D5) ** (u * u * (3.0 - 2.0 * u)))
        elif p < 0.44:
            u = (p - 0.28) / 0.16
            hz = FS5 * ((E5 / FS5) ** (u * u * (3.0 - 2.0 * u)))
        else:
            u = (p - 0.44) / 0.56
            hz = E5 * ((A5 / E5) ** ((u * u * (3.0 - 2.0 * u)) ** 0.85))
            if u > 0.72:
                tu = (u - 0.72) / 0.28
                hz *= 1.0 - 0.018 * (tu * tu)
        hz *= 1.0 + 0.004 * math.sin(2.0 * math.pi * 24.0 * t)
        phase += 2.0 * math.pi * hz / RATE

        h2_dyn = 0.17 * math.exp(-t / (seconds * 0.34))
        h3_dyn = 0.035 * math.exp(-t / (seconds * 0.20))
        tone = math.sin(phase) + h2_dyn * math.sin(2.0 * phase) + h3_dyn * math.sin(3.0 * phase)

        if p < 0.20:
            env = (0.5 - 0.5 * math.cos(math.pi * p / 0.20)) * 0.78
        elif p < 0.40:
            env = 0.78 - 0.22 * math.sin(math.pi * (p - 0.20) / 0.20)
        elif p < 0.58:
            env = 0.78 + 0.22 * (0.5 - 0.5 * math.cos(math.pi * (p - 0.40) / 0.18))
        else:
            env = (0.5 + 0.5 * math.cos(math.pi * (p - 0.58) / 0.42)) ** 1.35

        voice.append(gain * env * tone)
        b_env = math.exp(-((p - 0.10) / 0.10) ** 2) + 0.65 * math.exp(-((p - 0.46) / 0.08) ** 2)
        noise_raw.append((rng.random() * 2.0 - 1.0) * b_env)

    breath_sig = biquad_bandpass(noise_raw, 1150.0, q=3.0)
    bp = max((abs(x) for x in breath_sig), default=0.0)
    if bp > 1e-9:
        b_scale = (gain * 0.055) / bp
        return [voice[i] + breath_sig[i] * b_scale for i in range(count)]
    return voice


def mew(start_hz=E5, top_hz=A5 * 0.96, end_hz=D5, seconds=0.205, gain=1.0, seed=41):
    """The soft sub-song mew the Gray Catbird is named for: gentle vocal formant + warm glide."""
    count = int(round(seconds * RATE))
    rng = random.Random(seed)
    source = []
    noise_raw = []
    phase = 0.0
    rise = 0.27

    for i in range(count):
        p = i / max(count - 1, 1)
        t = i / RATE
        if p < rise:
            u = p / rise
            hz = start_hz * ((top_hz / start_hz) ** (u * u * (3.0 - 2.0 * u)))
        else:
            u = (p - rise) / (1.0 - rise)
            hz = top_hz * ((end_hz / top_hz) ** (u ** 1.35))
        hz *= 1.0 + 0.006 * math.sin(2.0 * math.pi * 22.0 * t)
        phase += 2.0 * math.pi * hz / RATE

        richness = 1.0 - 0.45 * p
        tone = (
            math.sin(phase)
            + 0.34 * richness * math.sin(2.0 * phase)
            + 0.14 * richness * math.sin(3.0 * phase)
            + 0.04 * richness * math.sin(4.0 * phase)
        )

        if p < 0.24:
            env = 0.5 - 0.5 * math.cos(math.pi * (p / 0.24))
        elif p < 0.46:
            env = 1.0
        else:
            env = (0.5 + 0.5 * math.cos(math.pi * (p - 0.46) / 0.54)) ** 1.25

        source.append(gain * env * tone)
        noise_raw.append((rng.random() * 2.0 - 1.0) * math.exp(-((p - 0.12) / 0.14) ** 2))

    body = biquad_lowpass(source, 1450.0, q=0.70)
    formant = biquad_bandpass(source, 1320.0, q=2.6)
    breath_sig = biquad_bandpass(noise_raw, 1350.0, q=2.8)
    b_peak = max((abs(x) for x in breath_sig), default=0.0)
    b_scale = (gain * 0.045) / max(b_peak, 1e-9)

    combined = [body[i] * 0.82 + formant[i] * 0.52 + breath_sig[i] * b_scale for i in range(count)]
    return biquad_lowpass(combined, 1950.0, q=0.72)


def finish(tracks, peak_db=IN_APP_PEAK_DB, lpf_hz=1850.0):
    """Mixes tracks, adds warm micro-cushion, clears DC, rolls off harsh highs, and normalizes."""
    raw = mix_at(tracks)
    cushioned = add_micro_cushion(raw)
    filtered = biquad_lowpass(biquad_highpass(cushioned, 110.0), lpf_hz, q=0.68)
    return normalize_peak_db(soft_fade_edges(filtered, 20.0), peak_db)


def carried(samples, peak_db=NOTIFICATION_PEAK_DB):
    """The same call, raised so it carries from a pocket without piercing on a phone speaker."""
    return normalize_peak_db(samples, peak_db)


SOUNDS = {
    # Poking the mascot. Three warm takes so he never says the same thing twice in a row.
    "bird-peep-1": finish([(0.0, chirrup(seconds=0.118, gain=1.0, seed=51))], peak_db=IN_APP_PEAK_DB, lpf_hz=1850.0),
    "bird-peep-2": finish(
        [(0.0, syllable(FS5, B5, 0.084, gain=1.0, peak_pos=0.26, breath=0.055, h2=0.17, tail_settle=0.982, seed=53))],
        peak_db=IN_APP_PEAK_DB,
        lpf_hz=1850.0,
    ),
    "bird-peep-3": finish(
        [
            (0.0, syllable(E5, A5, 0.056, gain=0.82, peak_pos=0.28, breath=0.055, h2=0.16, tail_settle=0.99, seed=54)),
            (0.074, syllable(A5, B5, 0.086, gain=1.0, peak_pos=0.25, breath=0.05, h2=0.17, tail_settle=0.98, seed=55)),
        ],
        peak_db=IN_APP_PEAK_DB,
        lpf_hz=1850.0,
    ),
    # Like: one low, round bloop-chirp.
    "bird-like": finish(
        [(0.0, syllable(A4, E5, 0.082, gain=1.0, peak_pos=0.28, breath=0.05, h2=0.17, tail_settle=0.985, seed=11))],
        peak_db=IN_APP_PEAK_DB,
        lpf_hz=1800.0,
    ),
    # Repost: the same soft chirp said twice, the second gentler and further away.
    "bird-repost": finish(
        [
            (0.0, syllable(FS5, A5, 0.058, gain=1.0, peak_pos=0.26, breath=0.055, h2=0.16, tail_settle=0.99, seed=16)),
            (0.095, syllable(FS5, A5, 0.058, gain=0.48, peak_pos=0.28, breath=0.04, h2=0.12, tail_settle=0.985, seed=17)),
        ],
        peak_db=IN_APP_PEAK_DB,
        lpf_hz=1820.0,
    ),
    # Follow: a shy two-syllable nest hello.
    "bird-follow": finish(
        [
            (0.0, syllable(D5, E5, 0.062, gain=0.78, peak_pos=0.28, breath=0.055, h2=0.15, tail_settle=0.99, seed=21)),
            (0.074, syllable(FS5, A5, 0.132, gain=1.0, peak_pos=0.25, breath=0.05, h2=0.18, tail_settle=0.982, seed=22)),
        ],
        peak_db=IN_APP_PEAK_DB,
        lpf_hz=1850.0,
    ),
    # Post published: three soft rising chirps, a gentle take-off.
    "bird-publish": finish(
        [
            (0.0, syllable(D5, E5, 0.056, gain=0.74, peak_pos=0.26, breath=0.06, h2=0.14, tail_settle=0.99, seed=31)),
            (0.060, syllable(FS5, A5, 0.060, gain=0.88, peak_pos=0.25, breath=0.055, h2=0.16, tail_settle=0.99, seed=32)),
            (0.124, syllable(A5, B5, 0.134, gain=1.0, peak_pos=0.24, breath=0.05, h2=0.18, tail_settle=0.978, seed=33)),
        ],
        peak_db=IN_APP_PEAK_DB,
        lpf_hz=1850.0,
    ),
    # Message sent: one soft upward chirp. Message received: its quieter mirror.
    "bird-message-sent": finish(
        [(0.0, syllable(E5, A5, 0.086, gain=1.0, peak_pos=0.26, breath=0.05, h2=0.17, tail_settle=0.988, seed=65))],
        peak_db=IN_APP_PEAK_DB,
        lpf_hz=1820.0,
    ),
    "bird-message-received": finish(
        [(0.0, syllable(A5, E5, 0.096, gain=1.0, peak_pos=0.24, breath=0.045, h2=0.16, tail_settle=0.99, seed=66))],
        peak_db=-19.0,
        lpf_hz=1800.0,
    ),
    # Pull-to-refresh brought in new posts: a quiet Gray Catbird sub-song mew.
    "bird-refresh": finish(
        [(0.0, mew(E5, A5 * 0.96, D5, seconds=0.205, gain=1.0, seed=41))],
        peak_db=-17.0,
        lpf_hz=1900.0,
    ),
}

# Push notifications. What someone did to you sounds like what you do in the app:
# their like is the like sound coming back.
NOTIFICATION_SOUNDS = {
    "bird-notify-like": carried(SOUNDS["bird-like"]),
    "bird-notify-repost": carried(SOUNDS["bird-repost"]),
    "bird-notify-follow": carried(SOUNDS["bird-follow"]),
    # Someone you subscribed to posted: their take-off.
    "bird-notify-post": carried(SOUNDS["bird-publish"]),
    # A reply, mention or quote: the sent chirp answered by the received one.
    "bird-notify-reply": finish(
        [
            (0.0, syllable(E5, A5, 0.082, gain=0.92, peak_pos=0.26, breath=0.05, h2=0.18, tail_settle=0.99, seed=63)),
            (0.120, syllable(A5, E5, 0.112, gain=1.0, peak_pos=0.24, breath=0.045, h2=0.18, tail_settle=0.988, seed=64)),
        ],
        peak_db=NOTIFICATION_PEAK_DB,
        lpf_hz=1800.0,
    ),
    # A message: two warm downward nest calls so it is never taken for a like.
    "bird-notify-message": finish(
        [
            (0.0, syllable(A5, E5, 0.095, gain=0.92, peak_pos=0.24, breath=0.05, h2=0.20, tail_settle=0.99, seed=61)),
            (0.148, syllable(B5, D5, 0.125, gain=1.0, peak_pos=0.22, breath=0.045, h2=0.20, tail_settle=0.988, seed=62)),
        ],
        peak_db=NOTIFICATION_PEAK_DB,
        lpf_hz=1800.0,
    ),
}


def write(path, samples):
    with wave.open(path, "wb") as out:
        out.setnchannels(1)
        out.setsampwidth(2)
        out.setframerate(RATE)
        out.writeframes(
            b"".join(struct.pack("<h", round(max(-1.0, min(1.0, s)) * 32767)) for s in samples)
        )


def main():
    here = os.path.dirname(os.path.abspath(__file__))
    default_out = os.path.join(here, "..", "..", "Catbird", "Resources", "Sounds")
    out_dir = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else default_out)
    os.makedirs(out_dir, exist_ok=True)
    for name, samples in sorted({**SOUNDS, **NOTIFICATION_SOUNDS}.items()):
        write(os.path.join(out_dir, name + ".wav"), samples)
        peak = max(abs(s) for s in samples)
        print(f"{name}.wav  {len(samples) / RATE * 1000:4.0f} ms  peak {20 * math.log10(peak):6.1f} dBFS")


if __name__ == "__main__":
    main()
