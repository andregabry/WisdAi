#!/usr/bin/env python3
"""Segment normalized JARVIS PT-BR studio clips at natural pauses and select the cleanest reference anchor.

Never modifies original files under `voice-profiles/jarvis/`. Produces clean 24 kHz
mono WAV segments + JSON dataset catalog with ASR transcripts inside `processed_jarvis/`.
"""

from __future__ import annotations

import json
import unicodedata
import wave
from pathlib import Path

import mlx.core as mx
import numpy as np
from mlx_audio.sts import load_model

from jarvis_dataset_lab import estimate_f0_hz, read_wav_mono, write_wav_mono


def segment_at_pauses(pcm: np.ndarray, sr: int, min_sec: float = 4.0, max_sec: float = 12.0) -> list[tuple[int, int]]:
    hop = int(sr * 0.02)  # 20 ms
    n_frames = len(pcm) // hop
    frames = pcm[: n_frames * hop].reshape(n_frames, hop)
    rms_db = 20.0 * np.log10(np.sqrt(np.mean(frames * frames, axis=1) + 1e-12))
    noise_floor = float(np.percentile(rms_db, 10))
    silence_thresh = max(noise_floor + 6.0, float(np.percentile(rms_db, 85)) - 26.0)
    is_sil = rms_db <= silence_thresh

    # Find contiguous silent midpoints >= 220 ms (11 frames)
    cut_points = [0]
    run = 0
    for i, s in enumerate(is_sil):
        if s:
            run += 1
        else:
            if run >= 11:
                mid = (i - run // 2) * hop
                cut_points.append(mid)
            run = 0
    cut_points.append(len(pcm))

    merged: list[tuple[int, int]] = []
    cur_start = cut_points[0]
    for nxt in cut_points[1:]:
        dur = (nxt - cur_start) / float(sr)
        if dur >= min_sec:
            if dur <= max_sec:
                merged.append((cur_start, nxt))
                cur_start = nxt
            else:
                merged.append((cur_start, cur_start + int(max_sec * sr)))
                cur_start = nxt
    return merged


def main() -> None:
    lab_dir = Path(__file__).resolve().parent
    work_dir = lab_dir / "processed_jarvis"
    norm_dir = work_dir / "normalized_24k"
    seg_dir = work_dir / "segments"
    seg_dir.mkdir(parents=True, exist_ok=True)

    probe_path = lab_dir / "lfm3_ptbr_probe_results.json"
    transcripts = json.loads(probe_path.read_text(encoding="utf-8")).get("jarvis_short_clip_transcripts", {})
    manifest_path = lab_dir / "jarvis_dataset_manifest.json"
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    clips_by_stem = {unicodedata.normalize("NFC", Path(c["filename"]).stem): c for c in manifest.get("clips", [])}

    all_segments = []
    best_anchor = None
    best_score = -1e9

    for wav_path in sorted(norm_dir.glob("*.wav")):
        if "18-58-" in wav_path.name:
            continue  # Keep 5m17s long-form file unsegmented separately
        pcm, sr = read_wav_mono(wav_path)
        norm_name = unicodedata.normalize("NFC", wav_path.name)
        norm_stem = unicodedata.normalize("NFC", wav_path.stem)
        clip_meta = clips_by_stem.get(norm_stem, {})
        spans = segment_at_pauses(pcm, sr)
        for idx, (s_idx, e_idx) in enumerate(spans):
            seg_pcm = pcm[s_idx:e_idx]
            dur = round((e_idx - s_idx) / float(sr), 2)
            seg_name = f"{norm_stem[:42]}__seg{idx:02d}.wav"
            seg_file = seg_dir / seg_name
            write_wav_mono(seg_file, seg_pcm, sr)
            snr = float(clip_meta.get("estimated_snr_db", 0.0))
            score = snr - abs(dur - 8.5) * 1.5
            item = {
                "segment_file": str(seg_file.relative_to(lab_dir)),
                "source_wav": norm_name,
                "duration_sec": dur,
                "source_snr_db": snr,
                "source_f0_hz": float(clip_meta.get("f0_median_hz", 0.0)),
                "source_transcript": transcripts.get(wav_path.name) or transcripts.get(norm_name, ""),
            }
            all_segments.append(item)
            if score > best_score and 5.0 <= dur <= 12.0:
                best_score = score
                best_anchor = (seg_pcm, sr, item)

    if best_anchor is not None:
        anchor_pcm, anchor_sr, anchor_info = best_anchor
        anchor_path = work_dir / "jarvis_reference_anchor_24k.wav"
        write_wav_mono(anchor_path, anchor_pcm, anchor_sr)
        hop = int(anchor_sr * 0.02)
        n_f = len(anchor_pcm) // hop
        fr = anchor_pcm[: n_f * hop].reshape(n_f, hop)
        rms = np.sqrt(np.mean(fr * fr, axis=1) + 1e-12)
        f0_med, _ = estimate_f0_hz(anchor_pcm, anchor_sr, rms > 0.15 * np.max(rms), hop)
        lfm3 = load_model("LiquidAI/LFM3-Audio-2B-MLX-4bit")
        asr_anchor = lfm3.generate(audio=str(anchor_path), task="asr", language="Portuguese", max_new_tokens=120, temperature=0.0)
        manifest["canonical_anchor"] = {
            **anchor_info,
            "anchor_f0_hz": f0_med,
            "anchor_exact_transcript": asr_anchor.text,
            "anchor_wav": str(anchor_path.relative_to(lab_dir)),
        }
    manifest["short_clip_transcripts"] = transcripts
    manifest["segments_count"] = len(all_segments)
    manifest["segments"] = all_segments
    manifest_path.write_text(json.dumps(manifest, indent=2, ensure_ascii=False), encoding="utf-8")
    print(json.dumps({
        "segments_count": len(all_segments),
        "canonical_anchor": manifest.get("canonical_anchor"),
    }, indent=2, ensure_ascii=False))


if __name__ == "__main__":
    main()
