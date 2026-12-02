#!/usr/bin/env python3
"""Evaluate the local 16 kHz Silero v6 ONNX export; never record the microphone."""
import argparse
import time
import wave

import numpy as np
import onnxruntime as ort


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("model", help="Path to the Silero v6 streaming ONNX model with h/c state")
    parser.add_argument("speech", help="Path to a non-private, 16-bit mono speech WAV")
    args = parser.parse_args()
    options = ort.SessionOptions()
    options.intra_op_num_threads = options.inter_op_num_threads = 1
    ort.disable_telemetry_events()
    session = ort.InferenceSession(args.model, sess_options=options, providers=["CPUExecutionProvider"])
    with wave.open(args.speech, "rb") as source:
        assert source.getnchannels() == 1 and source.getsampwidth() == 2
        samples = np.frombuffer(source.readframes(source.getnframes()), dtype="<i2").astype(np.float32) / 32768
        if source.getframerate() != 16000:
            times = np.arange(round(len(samples) * 16000 / source.getframerate()))
            samples = np.interp(times * source.getframerate() / 16000, np.arange(len(samples)), samples).astype(np.float32)

    rng = np.random.default_rng(4)
    silence = np.zeros(8000, dtype=np.float32)
    ambient = rng.normal(0, 0.003, len(samples)).astype(np.float32)
    cases = {
        "quiet": (samples * 0.08, True),
        "normal": (samples, True),
        "distant proxy (attenuation + noise)": (samples * 0.08 + ambient * 0.25, True),
        "ambient noise": (ambient, False),
        "silence": (np.zeros_like(samples), False),
        "short phrase": (samples[: min(len(samples), 9600)], True),
        "long phrase": (np.tile(samples, 3), True),
        "natural pause": (np.concatenate([samples, silence, samples]), True),
        "barge-in proxy (voice + residual playback)": (samples * 0.5 + ambient, True),
        "multiple turns": (np.concatenate([samples, silence, samples * 0.25]), True),
    }
    cpu_times = []
    for name, (signal, expected_speech) in cases.items():
        padded = np.pad(signal, (64, (-len(signal)) % 512))
        h = np.zeros((1, 1, 128), dtype=np.float32)
        c = np.zeros_like(h)
        scores = []
        for offset in range(0, len(padded) - 64, 512):
            start = time.perf_counter()
            probability, h, c = session.run(None, {"input": padded[offset:offset + 576][None, :], "h": h, "c": c})
            cpu_times.append((time.perf_counter() - start) * 1000)
            scores.append(float(probability[0]))
        speech = max(scores) >= 0.5
        print(f"{name}: peak={max(scores):.3f}, speech_frames={sum(score >= 0.5 for score in scores)}")
        assert speech == expected_speech, name
        if name in {"natural pause", "multiple turns"}:
            first_end = len(samples) // 512
            second_start = (len(samples) + len(silence)) // 512
            gap = scores[first_end + 4:second_start - 2]
            assert max(scores[:first_end]) >= 0.5 and max(scores[second_start:]) >= 0.5, name
            assert len(gap) >= 4 and max(gap) < 0.5, name
    print(f"CPU inference per 32 ms frame: P50={np.median(cpu_times):.3f} ms, P95={np.percentile(cpu_times, 95):.3f} ms")


if __name__ == "__main__":
    main()
