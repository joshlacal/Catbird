#!/usr/bin/env python3
"""Synthesizes the bird's voice: Catbird's interface sounds.

Every sound in the app comes from this one small voice, so they read as the
mascot rather than as assorted system beeps. A syllable is a soft sine "peep"
that glides in pitch and dies away fast; sounds differ only in how many
syllables they have and which way the pitch moves:

    up      something you did went out     (like, follow, send, publish)
    down    something arrived              (incoming message)
    repeat  something was passed along     (repost)

All of it is deliberately quiet (peaks around -17 dBFS) and short (< 0.3 s).
Pitches come from one pentatonic scale so any two sounds agree with each other.

Push notifications use the same calls, raised to -6 dBFS (NOTIFICATION_SOUNDS):
an interface sound is heard with the phone in the hand, a notification from a
pocket or across a room.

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
import struct
import sys
import wave

RATE = 44_100

# D major pentatonic, the only pitches the voice uses.
D5, E5, FS5, A5, B5 = 587.33, 659.26, 739.99, 880.00, 987.77
D6, E6, FS6, A6 = 1174.66, 1318.51, 1479.98, 1760.00


def syllable(start_hz, end_hz, seconds, decay, gain):
    """One peep: a pitch glide with a soft attack and an exponential tail."""
    count = int(seconds * RATE)
    attack = int(0.006 * RATE)
    release = int(0.012 * RATE)
    samples = []
    phase = 0.0
    for i in range(count):
        progress = i / max(count - 1, 1)
        # Glide in pitch space (exponential), easing out so it settles on the note.
        eased = 1 - (1 - progress) ** 2
        hz = start_hz * (end_hz / start_hz) ** eased
        phase += 2 * math.pi * hz / RATE
        # Mostly sine; a little second and third harmonic keeps it from sounding electronic.
        tone = math.sin(phase) + 0.16 * math.sin(2 * phase) + 0.05 * math.sin(3 * phase)
        envelope = math.exp(-(i / RATE) / decay)
        if i < attack:
            envelope *= 0.5 - 0.5 * math.cos(math.pi * i / attack)
        if i >= count - release:
            envelope *= 0.5 + 0.5 * math.cos(math.pi * (i - (count - release)) / release)
        samples.append(gain * envelope * tone)
    return samples


def mew(start_hz, top_hz, end_hz, seconds, gain, nasal):
    """The mew the catbird is named for: a quick rise, then a long nasal slide down."""
    count = int(seconds * RATE)
    rise = 0.22
    samples = []
    phase = 0.0
    for i in range(count):
        progress = i / max(count - 1, 1)
        if progress < rise:
            hz = start_hz * (top_hz / start_hz) ** (1 - (1 - progress / rise) ** 2)
        else:
            hz = top_hz * (end_hz / top_hz) ** (((progress - rise) / (1 - rise)) ** 1.6)
        phase += 2 * math.pi * hz / RATE
        # More upper harmonics than a peep: that is what makes it nasal and cat-like.
        tone = (
            math.sin(phase)
            + nasal * 0.42 * math.sin(2 * phase)
            + nasal * 0.22 * math.sin(3 * phase)
            + nasal * 0.08 * math.sin(4 * phase)
        )
        # Swell in, hold, fade out, with a faint flutter so it is a voice and not a slide whistle.
        envelope = math.sin(math.pi * progress / 0.36) ** 2 if progress < 0.18 else 1.0
        if progress > 0.55:
            envelope *= 0.5 + 0.5 * math.cos(math.pi * (progress - 0.55) / 0.45)
        envelope *= 1 - 0.06 * math.sin(2 * math.pi * 38 * i / RATE)
        samples.append(gain * envelope * tone / (1 + nasal * 0.5))
    return samples


def silence(seconds):
    return [0.0] * int(seconds * RATE)


def soften(samples, cutoff_hz=4200.0):
    """One-pole low-pass: takes the edge off, as if heard through a cushion."""
    alpha = 1 - math.exp(-2 * math.pi * cutoff_hz / RATE)
    out, state = [], 0.0
    for sample in samples:
        state += alpha * (sample - state)
        out.append(state)
    return out


def sequence(*parts):
    samples = []
    for part in parts:
        samples.extend(part)
    return soften(samples + silence(0.02))


# name -> samples. Gains are linear peak targets; after softening nothing peaks above about -17 dBFS.
SOUNDS = {
    # Poking the mascot. Three takes so he never says the same thing twice in a row.
    "bird-peep-1": sequence(syllable(D6, A6, 0.085, 0.034, 0.16)),
    "bird-peep-2": sequence(syllable(E6, A6, 0.075, 0.030, 0.16)),
    "bird-peep-3": sequence(
        syllable(B5, E6, 0.055, 0.026, 0.14), silence(0.022), syllable(E6, A6, 0.070, 0.032, 0.16)
    ),
    # Like: one low, round bloop.
    "bird-like": sequence(syllable(D5, A5, 0.065, 0.028, 0.17)),
    # Repost: the same note said twice, the second one further away.
    "bird-repost": sequence(
        syllable(A5, B5, 0.050, 0.024, 0.15), silence(0.050), syllable(A5, B5, 0.050, 0.024, 0.07)
    ),
    # Follow: a rising fifth, a small hello.
    "bird-follow": sequence(
        syllable(A5, A5, 0.060, 0.030, 0.14), silence(0.018), syllable(D6, E6, 0.120, 0.050, 0.16)
    ),
    # Post published: three quick rising peeps, a little take-off.
    "bird-publish": sequence(
        syllable(E5, FS5, 0.050, 0.024, 0.13),
        silence(0.012),
        syllable(A5, B5, 0.050, 0.024, 0.15),
        silence(0.012),
        syllable(E6, FS6, 0.130, 0.055, 0.16),
    ),
    # Message sent: one upward whoop. Message received: its mirror, quieter.
    "bird-message-sent": sequence(syllable(FS5, D6, 0.075, 0.032, 0.14)),
    "bird-message-received": sequence(syllable(D6, A5, 0.085, 0.036, 0.11)),
    # Pull-to-refresh brought in new posts: a short mew.
    "bird-refresh": sequence(mew(A5, D6, FS5, 0.170, 0.19, 0.8)),
}

NOTIFICATION_PEAK_DB = -6.0


def carried(samples):
    """The same call, raised so it carries from a pocket or across a room."""
    peak = max(abs(s) for s in samples)
    scale = 10 ** (NOTIFICATION_PEAK_DB / 20) / peak
    return [s * scale for s in samples]


# Push notifications. What someone did to you sounds like what you do in the app:
# their like is the like sound coming back.
NOTIFICATION_SOUNDS = {
    "bird-notify-like": carried(SOUNDS["bird-like"]),
    "bird-notify-repost": carried(SOUNDS["bird-repost"]),
    "bird-notify-follow": carried(SOUNDS["bird-follow"]),
    # Someone you subscribed to posted: their take-off.
    "bird-notify-post": carried(SOUNDS["bird-publish"]),
    # A reply, mention or quote: the sent whoop answered by the received one.
    "bird-notify-reply": carried(
        sequence(syllable(FS5, D6, 0.075, 0.032, 0.14), silence(0.045), syllable(D6, A5, 0.110, 0.045, 0.14))
    ),
    # A message: the received whoop, called twice so it is never taken for a like.
    "bird-notify-message": carried(
        sequence(syllable(D6, A5, 0.085, 0.036, 0.14), silence(0.070), syllable(E6, A5, 0.110, 0.045, 0.14))
    ),
}


def write(path, samples):
    with wave.open(path, "wb") as out:
        out.setnchannels(1)
        out.setsampwidth(2)
        out.setframerate(RATE)
        out.writeframes(b"".join(struct.pack("<h", round(max(-1.0, min(1.0, s)) * 32767)) for s in samples))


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
