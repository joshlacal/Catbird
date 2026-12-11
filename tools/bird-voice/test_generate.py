#!/usr/bin/env python3
"""Acoustic and contract tests for Catbird's bird-voice synthesizer."""

import math
import os
import struct
import subprocess
import sys
import tempfile
import unittest
import wave

SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "generate.py")
COMMITTED_SOUNDS_DIR = os.path.abspath(
    os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "Catbird", "Resources", "Sounds")
)

EXPECTED_IN_APP = {
    "bird-peep-1.wav",
    "bird-peep-2.wav",
    "bird-peep-3.wav",
    "bird-like.wav",
    "bird-repost.wav",
    "bird-follow.wav",
    "bird-publish.wav",
    "bird-message-sent.wav",
    "bird-message-received.wav",
}

# Pull-to-refresh: three pitch takes each of the tock, the chip and the soft chip.
REFRESH_TAKES = ("1", "2", "3")
EXPECTED_REFRESH_TOCKS = {f"bird-refresh-tock-{t}.wav" for t in REFRESH_TAKES}
EXPECTED_REFRESH_CHIPS = {f"bird-refresh-{t}.wav" for t in REFRESH_TAKES}
EXPECTED_REFRESH_SOFT = {f"bird-refresh-soft-{t}.wav" for t in REFRESH_TAKES}
EXPECTED_REFRESH = EXPECTED_REFRESH_TOCKS | EXPECTED_REFRESH_CHIPS | EXPECTED_REFRESH_SOFT

EXPECTED_NOTIFY = {
    "bird-notify-like.wav",
    "bird-notify-repost.wav",
    "bird-notify-follow.wav",
    "bird-notify-reply.wav",
    "bird-notify-post.wav",
    "bird-notify-message.wav",
}

EXPECTED_ALL = EXPECTED_IN_APP | EXPECTED_REFRESH | EXPECTED_NOTIFY


def run_generator(out_dir):
    result = subprocess.run(
        [sys.executable, SCRIPT, out_dir],
        check=True,
        capture_output=True,
        text=True,
    )
    return result.stdout


def read_wav(path):
    with wave.open(path, "rb") as wf:
        params = wf.getparams()
        raw = wf.readframes(params.nframes)
    samples = [v / 32767.0 for (v,) in struct.iter_unpack("<h", raw)]
    return params, samples


def sounding_ms(samples, sample_rate, floor_db=-40.0):
    """How long a clip stays above floor_db relative to its own peak."""
    peak = max(abs(s) for s in samples)
    floor = peak * (10.0 ** (floor_db / 20.0))
    loud = [i for i, s in enumerate(samples) if abs(s) > floor]
    return (loud[-1] - loud[0]) / sample_rate * 1000.0


def rising_crossing_hz(samples, sample_rate):
    """Mean pitch from upward zero crossings."""
    rising = [i for i in range(len(samples) - 1) if samples[i] < 0.0 <= samples[i + 1]]
    return sample_rate * (len(rising) - 1) / (rising[-1] - rising[0])


def goertzel_power(samples, sample_rate, target_hz):
    """Exact DFT bin power at target_hz using Goertzel's recurrence."""
    omega = 2.0 * math.pi * target_hz / sample_rate
    coeff = 2.0 * math.cos(omega)
    s_prev = 0.0
    s_prev2 = 0.0
    for x in samples:
        s = x + coeff * s_prev - s_prev2
        s_prev2 = s_prev
        s_prev = s
    return s_prev2 * s_prev2 + s_prev * s_prev - coeff * s_prev * s_prev2


class BirdVoiceGeneratorTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls._tmp = tempfile.TemporaryDirectory()
        cls.out_dir = cls._tmp.name
        run_generator(cls.out_dir)
        cls.clips = {}
        for name in sorted(os.listdir(cls.out_dir)):
            if name.endswith(".wav"):
                cls.clips[name] = read_wav(os.path.join(cls.out_dir, name))

    @classmethod
    def tearDownClass(cls):
        cls._tmp.cleanup()

    def test_exact_file_inventory(self):
        self.assertEqual(set(self.clips.keys()), EXPECTED_ALL)
        for name, (params, samples) in self.clips.items():
            with self.subTest(name=name):
                self.assertEqual(params.nchannels, 1)
                self.assertEqual(params.sampwidth, 2)
                self.assertEqual(params.framerate, 44_100)
                self.assertGreater(len(samples), 0)

    def test_committed_sounds_match_generator(self):
        committed_dir = COMMITTED_SOUNDS_DIR
        committed_wavs = {f for f in os.listdir(committed_dir) if f.endswith(".wav")}
        self.assertEqual(committed_wavs, EXPECTED_ALL)
        for name in sorted(EXPECTED_ALL):
            with self.subTest(name=name):
                with (
                    open(os.path.join(committed_dir, name), "rb") as committed,
                    open(os.path.join(self.out_dir, name), "rb") as generated,
                ):
                    self.assertEqual(
                        committed.read(),
                        generated.read(),
                        f"{name} on disk is out of sync with tools/bird-voice/generate.py",
                    )

    def test_deterministic_output(self):
        with tempfile.TemporaryDirectory() as dir_a, tempfile.TemporaryDirectory() as dir_b:
            run_generator(dir_a)
            run_generator(dir_b)
            for name in sorted(EXPECTED_ALL):
                with self.subTest(name=name):
                    with open(os.path.join(dir_a, name), "rb") as fa, open(os.path.join(dir_b, name), "rb") as fb:
                        self.assertEqual(fa.read(), fb.read())

    def test_duration_and_loudness_targets(self):
        peaks_db = {}
        for name, (params, samples) in self.clips.items():
            duration_ms = len(samples) / params.framerate * 1000.0
            peak = max(abs(s) for s in samples)
            peak_db = 20.0 * math.log10(max(peak, 1e-9))
            peaks_db[name] = peak_db
            with self.subTest(name=name):
                self.assertGreaterEqual(duration_ms, 50.0, f"{name} too short: {duration_ms:.1f} ms")
                self.assertLessEqual(duration_ms, 330.0, f"{name} exceeds 330 ms ceiling: {duration_ms:.1f} ms")
                if name in EXPECTED_IN_APP:
                    self.assertGreaterEqual(peak_db, -20.0, f"{name} too quiet: {peak_db:.2f} dBFS")
                    self.assertLessEqual(peak_db, -16.5, f"{name} too hot: {peak_db:.2f} dBFS")
                elif name in EXPECTED_REFRESH_TOCKS:
                    self.assertAlmostEqual(peak_db, -21.0, delta=0.1)
                elif name in EXPECTED_REFRESH_CHIPS:
                    self.assertAlmostEqual(peak_db, -20.0, delta=0.1)
                elif name in EXPECTED_REFRESH_SOFT:
                    self.assertAlmostEqual(peak_db, -26.0, delta=0.1)
                else:
                    self.assertGreaterEqual(peak_db, -11.5, f"{name} notify too quiet: {peak_db:.2f} dBFS")
                    self.assertLessEqual(peak_db, -10.5, f"{name} notify too hot: {peak_db:.2f} dBFS")
        self.assertLess(
            peaks_db["bird-message-received.wav"],
            peaks_db["bird-message-sent.wav"],
            "message-received must remain quieter than message-sent",
        )

    def test_refresh_sounds_are_small(self):
        """The tock is a tap, the chip is well under a tenth of a second, and nothing rings above 3.5 kHz."""
        freqs = list(range(100, 8050, 50))
        for name in sorted(EXPECTED_REFRESH):
            params, samples = self.clips[name]
            with self.subTest(name=name):
                length = sounding_ms(samples, params.framerate)
                if name in EXPECTED_REFRESH_TOCKS:
                    self.assertLessEqual(length, 25.0, f"{name} rings for {length:.0f} ms")
                else:
                    self.assertLessEqual(length, 50.0, f"{name} lasts {length:.0f} ms")
                    self.assertGreaterEqual(length, 30.0)
                power = [goertzel_power(samples, params.framerate, hz) for hz in freqs]
                total = sum(power)
                above = sum(p for hz, p in zip(freqs, power) if hz >= 3500) / total
                scoop = sum(p for hz, p in zip(freqs, power) if 1600 <= hz < 2500) / total
                self.assertLess(above, 0.01, f"{name}: {above * 100:.1f}% above 3.5 kHz")
                self.assertLess(scoop, 0.02, f"{name}: {scoop * 100:.1f}% in 1.6-2.5 kHz")

    def test_refresh_takes_are_pitch_shifted(self):
        """Take 1 is about 2.5 % flat of take 2 and take 3 about 2.5 % sharp."""
        rate = 44_100
        window = slice(int(0.008 * rate), int(0.040 * rate))
        hz = {t: rising_crossing_hz(self.clips[f"bird-refresh-{t}.wav"][1][window], rate) for t in REFRESH_TAKES}
        self.assertAlmostEqual(hz["1"] / hz["2"], 0.975, delta=0.012)
        self.assertAlmostEqual(hz["3"] / hz["2"], 1.025, delta=0.012)
        for group in (EXPECTED_REFRESH_TOCKS, EXPECTED_REFRESH_CHIPS, EXPECTED_REFRESH_SOFT):
            takes = [self.clips[name][1] for name in sorted(group)]
            self.assertEqual(len({tuple(take) for take in takes}), 3)

    def test_no_dc_offset_or_boundary_clicks(self):
        for name, (_, samples) in self.clips.items():
            with self.subTest(name=name):
                mean = sum(samples) / len(samples)
                self.assertLess(abs(mean), 0.002, f"{name} DC offset too high: {mean:.5f}")
                start_peak = max(abs(s) for s in samples[:4])
                end_peak = max(abs(s) for s in samples[-8:])
                self.assertLess(start_peak, 0.001, f"{name} start click: {start_peak:.5f}")
                self.assertLess(end_peak, 0.001, f"{name} end click: {end_peak:.5f}")

    def test_warm_spectrum_and_no_clipping(self):
        freqs = list(range(100, 8100, 100))
        for name, (params, samples) in self.clips.items():
            with self.subTest(name=name):
                peak = max(abs(s) for s in samples)
                self.assertLess(peak, 0.98, f"{name} clips/saturates: {peak:.4f}")
                total_e = 0.0
                high_e = 0.0
                weighted_hz = 0.0
                for hz in freqs:
                    p = goertzel_power(samples, params.framerate, hz)
                    total_e += p
                    weighted_hz += hz * p
                    if hz >= 2500:
                        high_e += p
                self.assertGreater(total_e, 0.0)
                ratio = high_e / total_e
                centroid = weighted_hz / total_e
                self.assertLess(
                    ratio,
                    0.08,
                    f"{name} has too much harsh energy >= 2.5 kHz: {ratio * 100:.1f}%",
                )
                self.assertLess(
                    centroid,
                    1150.0,
                    f"{name} spectral centroid too shrill: {centroid:.0f} Hz",
                )


if __name__ == "__main__":
    unittest.main()
