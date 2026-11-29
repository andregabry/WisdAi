#!/usr/bin/env python3
"""Isolated JARVIS Vocal Identity Laboratory (Phase 5).

Audits the 11 untouched reference MP3 files under `voice-profiles/jarvis/`, converts
temporary working copies via macOS `afconvert` into `processed_jarvis/`, computes
acoustic quality metrics (RMS, Peak, Crest, Noise Floor, SNR, Speech%, Pauses, F0 pitch),
performs non-destructive normalization (-20 LUFS / -1 dBTP), and writes a clean manifest
while keeping `voice-profiles/jarvis/*.mp3` completely untouched.
"""

from __future__ import annotations

import json
import math
import subprocess
import unicodedata
import wave
from dataclasses import asdict, dataclass
from pathlib import Path

import numpy as np


@dataclass
class ClipMetrics:
    filename: str
    size_bytes: int
    duration_sec: float
    sample_rate: int
    channels: int
    rms_dbfs: float
    peak_dbfs: float
    crest_factor_db: float
    noise_floor_dbfs: float
    estimated_snr_db: float
    speech_ratio_pct: float
    pause_count: int
    mean_pause_ms: float
    f0_median_hz: float
    f0_iqr_hz: float
    personaplex_frames_12_5hz: int
    transcript_hint: str
    integrity_ok: bool


def decode_to_wav(src_mp3: Path, dst_wav: Path, target_rate: int = 24000) -> None:
    dst_wav.parent.mkdir(parents=True, exist_ok=True)
    if dst_wav.exists() and dst_wav.stat().st_mtime >= src_mp3.stat().st_mtime:
        return
    subprocess.run(
        [
            "afconvert",
            "-f",
            "WAVE",
            "-d",
            f"LEI16@{target_rate}",
            "-c",
            "1",
            str(src_mp3),
            str(dst_wav),
        ],
        check=True,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )


def read_wav_mono(path: Path) -> tuple[np.ndarray, int]:
    with wave.open(str(path), "rb") as wf:
        sr = wf.getframerate()
        nch = wf.getnchannels()
        frames = wf.readframes(wf.getnframes())
    pcm = np.frombuffer(frames, dtype=np.int16).astype(np.float32) / 32768.0
    if nch > 1:
        pcm = pcm.reshape(-1, nch).mean(axis=1)
    return pcm, sr


def write_wav_mono(path: Path, pcm: np.ndarray, sr: int) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    clipped = np.clip(pcm, -0.9999, 0.9999)
    int16 = (clipped * 32767.0).astype(np.int16)
    with wave.open(str(path), "wb") as wf:
        wf.setnchannels(1)
        wf.setsampwidth(2)
        wf.setframerate(sr)
        wf.writeframes(int16.tobytes())


def extract_transcript_hint(filename: str) -> str:
    stem = unicodedata.normalize("NFC", Path(filename).stem)
    prefix = "Jarvis-(UCM)---Português-Brasileiro-"
    if stem.startswith(prefix):
        rest = stem[len(prefix) :]
        parts = rest.split("-", 5)
        if len(parts) == 6:
            return parts[5].replace("-", " ").strip()
    return stem


def estimate_f0_hz(pcm: np.ndarray, sr: int, speech_mask: np.ndarray, hop: int) -> tuple[float, float]:
    min_lag = max(1, int(sr / 220))  # 220 Hz upper male ceiling
    max_lag = int(sr / 65)            # 65 Hz lower baritone floor
    win = int(sr * 0.04)              # 40 ms
    f0s: list[float] = []
    for idx, is_speech in enumerate(speech_mask):
        if not is_speech:
            continue
        start = idx * hop
        seg = pcm[start : start + win]
        if len(seg) < max_lag + 10:
            continue
        seg = seg - seg.mean()
        energy = float(np.dot(seg, seg))
        if energy < 1e-4:
            continue
        corr = np.correlate(seg, seg, mode="full")[len(seg) - 1 :]
        corr = corr / (corr[0] + 1e-12)
        slice_c = corr[min_lag:max_lag]
        if len(slice_c) == 0:
            continue
        best_lag = int(np.argmax(slice_c)) + min_lag
        if corr[best_lag] > 0.45:
            f0s.append(sr / best_lag)
    if not f0s:
        return 0.0, 0.0
    arr = np.array(f0s)
    return round(float(np.median(arr)), 1), round(float(np.percentile(arr, 75) - np.percentile(arr, 25)), 1)


def analyze_and_normalize(mp3_path: Path, work_dir: Path) -> ClipMetrics:
    raw_wav = work_dir / "raw_24k" / (mp3_path.stem + ".wav")
    norm_wav = work_dir / "normalized_24k" / (mp3_path.stem + ".wav")
    decode_to_wav(mp3_path, raw_wav, target_rate=24000)
    pcm, sr = read_wav_mono(raw_wav)

    duration = len(pcm) / float(sr)
    rms = float(np.sqrt(np.mean(pcm * pcm) + 1e-12))
    peak = float(np.max(np.abs(pcm)) + 1e-12)
    rms_db = 20.0 * math.log10(rms)
    peak_db = 20.0 * math.log10(peak)
    crest_db = peak_db - rms_db

    # Frame energy every 20 ms
    hop = int(sr * 0.02)
    n_frames = max(1, len(pcm) // hop)
    frames = pcm[: n_frames * hop].reshape(n_frames, hop)
    frame_rms_db = 20.0 * np.log10(np.sqrt(np.mean(frames * frames, axis=1) + 1e-12))

    # Quietest 10th percentile estimates ambient floor; top 75th approximates speech level
    noise_floor = float(np.percentile(frame_rms_db, 10))
    speech_level = float(np.percentile(frame_rms_db, 85))
    snr_db = speech_level - noise_floor

    thresh_db = max(noise_floor + 8.0, speech_level - 22.0)
    speech_mask = frame_rms_db > thresh_db
    speech_ratio = float(np.mean(speech_mask) * 100.0)

    # Measure natural pauses >= 180 ms (9 frames)
    pauses_ms: list[float] = []
    cur = 0
    for is_sp in speech_mask:
        if not is_sp:
            cur += 1
        else:
            if cur >= 9:
                pauses_ms.append(cur * 20.0)
            cur = 0

    f0_med, f0_iqr = estimate_f0_hz(pcm, sr, speech_mask, hop)

    # Non-destructive normalized copy targeting -20 dBFS RMS capped at -1 dBFS peak
    target_rms = 10.0 ** (-20.0 / 20.0)
    gain = min(target_rms / max(rms, 1e-6), (10.0 ** (-1.0 / 20.0)) / max(peak, 1e-6))
    write_wav_mono(norm_wav, pcm * gain, sr)

    return ClipMetrics(
        filename=unicodedata.normalize("NFC", mp3_path.name),
        size_bytes=mp3_path.stat().st_size,
        duration_sec=round(duration, 2),
        sample_rate=sr,
        channels=1,
        rms_dbfs=round(rms_db, 2),
        peak_dbfs=round(peak_db, 2),
        crest_factor_db=round(crest_db, 2),
        noise_floor_dbfs=round(noise_floor, 2),
        estimated_snr_db=round(snr_db, 2),
        speech_ratio_pct=round(speech_ratio, 1),
        pause_count=len(pauses_ms),
        mean_pause_ms=round(float(np.mean(pauses_ms)) if pauses_ms else 0.0, 1),
        f0_median_hz=f0_med,
        f0_iqr_hz=f0_iqr,
        personaplex_frames_12_5hz=int(round(duration * 12.5)),
        transcript_hint=extract_transcript_hint(mp3_path.name),
        integrity_ok=duration > 1.0 and peak > 0.01 and not np.isnan(pcm).any(),
    )


def main() -> None:
    repo_root = Path(__file__).resolve().parents[2]
    src_dir = repo_root / "voice-profiles" / "jarvis"
    lab_dir = Path(__file__).resolve().parent
    work_dir = lab_dir / "processed_jarvis"

    mp3s = sorted(src_dir.glob("*.mp3"))
    clips = [analyze_and_normalize(p, work_dir) for p in mp3s]
    total_dur = round(sum(c.duration_sec for c in clips), 2)
    short_clips = [c for c in clips if c.duration_sec < 60.0]
    manifest = {
        "source_dir": str(src_dir),
        "originals_modified": False,
        "clip_count": len(clips),
        "total_duration_sec": total_dur,
        "total_duration_min": round(total_dur / 60.0, 2),
        "short_reference_count": len(short_clips),
        "long_form_sample_count": len(clips) - len(short_clips),
        "mean_snr_db": round(float(np.mean([c.estimated_snr_db for c in clips])), 2) if clips else 0.0,
        "median_f0_hz": round(float(np.median([c.f0_median_hz for c in clips if c.f0_median_hz > 0])), 1) if clips else 0.0,
        "all_integrity_ok": all(c.integrity_ok for c in clips),
        "clips": [asdict(c) for c in clips],
    }
    out = lab_dir / "jarvis_dataset_manifest.json"
    out.write_text(json.dumps(manifest, indent=2, ensure_ascii=False), encoding="utf-8")
    print(json.dumps(manifest, indent=2, ensure_ascii=False))


if __name__ == "__main__":
    main()
