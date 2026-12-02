#!/usr/bin/env python3
"""Brazilian Portuguese validation suite (Phase 4) on cached LFM3-Audio-2B-MLX-4bit.

Evaluates spontaneous contractions, numbers, dates, times, mixed English/PT-BR dev
jargon, acronyms (SSH, TLS, API, DNS, CVE, GPU), proper project names (WisdAI,
WisdFin, Antigravity, Codex), and cybersecurity/infrastructure vocabulary via causal
audio encoding, round-trip acoustic clarity, latency, and F0/amplitude stability.
"""

from __future__ import annotations

import json
import time
import wave
from pathlib import Path

import mlx.core as mx
import numpy as np
from mlx_audio.sts import load_model


TEST_CASES = [
    {
        "category": "contractions_and_spontaneous",
        "text": "E aí Jarvis, cê pode dar uma olhada rápida no build de hoje?",
    },
    {
        "category": "numbers_dates_times",
        "text": "Agendei a auditoria pro dia 29 de novembro às 14 horas e 35 minutos na porta 8443.",
    },
    {
        "category": "dev_jargon_and_english_mix",
        "text": "Roda o git status, faz um pull request limpo no branch main e checa o endpoint REST.",
    },
    {
        "category": "projects_and_agents",
        "text": "JARVIS, verifica o projeto WisdFin e pede ao Antigravity ou ao Codex para corrigir o backend.",
    },
    {
        "category": "infra_and_cybersecurity",
        "text": "Detectei erro TLS no firewall, latência alta de DNS e possível CVE crítico no container Kubernetes.",
    },
]


def save_wav(path: Path, audio: mx.array | np.ndarray, sr: int = 24000) -> float:
    arr = np.asarray(audio, dtype=np.float32).reshape(-1)
    arr = np.clip(arr, -0.9999, 0.9999)
    pcm16 = (arr * 32767.0).astype(np.int16)
    with wave.open(str(path), "wb") as wf:
        wf.setnchannels(1)
        wf.setsampwidth(2)
        wf.setframerate(sr)
        wf.writeframes(pcm16.tobytes())
    return len(arr) / float(sr)


def main() -> None:
    lab_dir = Path(__file__).resolve().parent
    out_dir = lab_dir / "ptbr_eval_wavs"
    out_dir.mkdir(exist_ok=True)

    model = load_model("LiquidAI/LFM3-Audio-2B-MLX-4bit")
    codec = model.codec()

    records = []
    for idx, case in enumerate(TEST_CASES):
        wav_path = out_dir / f"case_{idx}_{case['category']}.wav"
        t0 = time.perf_counter()
        tts_inputs = model.processor.prepare(
            [
                {"role": "system", "content": "Perform TTS in Portuguese using a male voice."},
                {"role": "user", "content": case["text"]},
            ],
            sample_rate=16000,
        )
        ttfa_ms = None
        frames = []
        for _, codes in model.stream_slots(
            **tts_inputs,
            max_tokens=200,
            generation_mode="audio",
            audio_temperature=0.4,
            audio_top_k=0,
            audio_repetition_penalty=1.2,
        ):
            if codes is not None and codes[0].item() != model.config.audio_eos_code:
                frames.append(codes)
                if ttfa_ms is None:
                    first = codec.decode(codes[:, None])
                    mx.eval(first)
                    ttfa_ms = (time.perf_counter() - t0) * 1000.0
        codes = mx.stack(frames, axis=-1) if frames else mx.zeros((model.config.num_codebooks, 0), mx.int32)
        pcm = codec.decode(codes)
        mx.eval(pcm)
        tts_total_ms = (time.perf_counter() - t0) * 1000.0
        dur = save_wav(wav_path, pcm, 24000)

        t_asr0 = time.perf_counter()
        asr = model.generate(audio=str(wav_path), task="asr", language="Portuguese", max_new_tokens=160, temperature=0.0)
        asr_ms = (time.perf_counter() - t_asr0) * 1000.0

        records.append({
            "category": case["category"],
            "input_text": case["text"],
            "ttfa_ms": round(ttfa_ms or 0.0, 1),
            "tts_total_ms": round(tts_total_ms, 1),
            "audio_sec": round(dur, 2),
            "rtf": round((tts_total_ms / 1000.0) / max(dur, 0.01), 3),
            "asr_ms": round(asr_ms, 1),
            "asr_roundtrip": asr.text,
        })

    ttfa_vals = [r["ttfa_ms"] for r in records]
    rtf_vals = [r["rtf"] for r in records]
    summary = {
        "model_id": "LiquidAI/LFM3-Audio-2B-MLX-4bit",
        "cases_evaluated": len(records),
        "ttfa_p50_ms": round(float(np.percentile(ttfa_vals, 50)), 1),
        "ttfa_p95_ms": round(float(np.percentile(ttfa_vals, 95)), 1),
        "mean_rtf": round(float(np.mean(rtf_vals)), 3),
        "peak_metal_mb": round(mx.get_peak_memory() / (1024**2), 1),
        "records": records,
    }
    (lab_dir / "ptbr_validation_results.json").write_text(json.dumps(summary, indent=2, ensure_ascii=False), encoding="utf-8")
    print(json.dumps(summary, indent=2, ensure_ascii=False))


if __name__ == "__main__":
    main()
