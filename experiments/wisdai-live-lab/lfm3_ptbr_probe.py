#!/usr/bin/env python3
"""Warm latency, PT-BR S2S conversation test, pitch comparison, and JARVIS ASR manifest."""

from __future__ import annotations

import json
import time
import wave
from pathlib import Path

import mlx.core as mx
import numpy as np
from mlx_audio.sts import load_model

from jarvis_dataset_lab import estimate_f0_hz, read_wav_mono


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
    model = load_model("LiquidAI/LFM3-Audio-2B-MLX-4bit")
    codec = model.codec()

    # 1. Generate a realistic PT-BR user query audio clip
    q_audio = model.generate(
        text="Bom dia Jarvis, quais projetos estão ativos agora?",
        task="tts",
        language="Portuguese",
        voice="male",
        max_new_tokens=150,
        audio_temperature=0.4,
        audio_top_k=0,
        audio_repetition_penalty=1.2,
    )
    q_wav = lab_dir / "test_user_question_ptbr.wav"
    save_wav(q_wav, q_audio.audio, 24000)

    # 2. Measure Warm Latency across 5 streaming audio-start runs (TTFT, TTFA, per-slot ms)
    warm_ttfa = []
    warm_slot_ms = []
    sample_inputs = model.processor.prepare(
        [
            {"role": "system", "content": "Perform TTS in Portuguese using a male voice."},
            {"role": "user", "content": "Verificado. O backend compilou sem falhas."},
        ],
        sample_rate=16000,
    )
    for run in range(6):
        t0 = time.perf_counter()
        got_first = False
        prev_t = t0
        frames = []
        for _, codes in model.stream_slots(
            **sample_inputs,
            max_tokens=48,
            generation_mode="audio",
            audio_temperature=0.4,
            audio_top_k=0,
            audio_repetition_penalty=1.2,
        ):
            now = time.perf_counter()
            if codes is not None and codes[0].item() != model.config.audio_eos_code:
                frames.append(codes)
                if not got_first:
                    pcm = codec.decode(codes[:, None])
                    mx.eval(pcm)
                    if run > 0:
                        warm_ttfa.append((time.perf_counter() - t0) * 1000.0)
                    got_first = True
                elif run > 0:
                    warm_slot_ms.append((now - prev_t) * 1000.0)
            prev_t = now

    # 3. Test PT-BR Conversational S2S (`task='sts'` with system role + PT-BR user question)
    s2s_runs = {}
    for label, prompt, mode in [
        ("sts_en_prompt_pt_q", "You are JARVIS. Answer concisely in Brazilian Portuguese using interleaved text and audio.", "interleaved"),
        ("chat_pt_answer_text_only", "Você é o JARVIS, assistente técnico conciso em português brasileiro. Responda a pergunta do usuário em 1 frase curta e direta.", None),
    ]:
        t_s = time.perf_counter()
        if mode is None:
            res = model.generate(audio=str(q_wav), task="chat", system_prompt=prompt, max_new_tokens=96, temperature=0.2)
            audio_s = 0.0
        else:
            res = model.generate(audio=str(q_wav), task="sts", system_prompt=prompt, max_new_tokens=160, temperature=0.2, audio_temperature=0.5, audio_top_k=64, generation_mode="interleaved")
            audio_s = save_wav(lab_dir / f"probe_{label}.wav", res.audio, 24000) if res.audio is not None and len(res.audio) > 0 else 0.0
        s2s_runs[label] = {
            "latency_ms": round((time.perf_counter() - t_s) * 1000.0, 1),
            "audio_seconds": round(audio_s, 2),
            "text": res.text,
        }

    # 4. Measure F0 pitch of LFM3 Portuguese male voice vs JARVIS reference
    tts_pcm, tts_sr = read_wav_mono(lab_dir / "lfm3_ptbr_tts_prompt.wav")
    hop = int(tts_sr * 0.02)
    n_f = max(1, len(tts_pcm) // hop)
    fr = tts_pcm[: n_f * hop].reshape(n_f, hop)
    e = np.sqrt(np.mean(fr * fr, axis=1) + 1e-12)
    mask = e > (0.15 * np.max(e))
    lfm3_f0, lfm3_iqr = estimate_f0_hz(tts_pcm, tts_sr, mask, hop)

    # 5. Transcribe all 10 short normalized JARVIS reference clips accurately for dataset manifest
    norm_dir = lab_dir / "processed_jarvis" / "normalized_24k"
    transcripts = {}
    for wp in sorted(norm_dir.glob("*.wav")):
        if "18-58-" in wp.name:
            continue
        tr = model.generate(audio=str(wp), task="asr", language="Portuguese", max_new_tokens=180, temperature=0.0)
        transcripts[wp.name] = tr.text

    report = {
        "warm_ttfa_p50_ms": round(float(np.percentile(warm_ttfa, 50)), 1),
        "warm_ttfa_p95_ms": round(float(np.percentile(warm_ttfa, 95)), 1),
        "warm_audio_frame_80ms_gen_p50_ms": round(float(np.percentile(warm_slot_ms, 50)), 2),
        "warm_audio_frame_80ms_gen_p95_ms": round(float(np.percentile(warm_slot_ms, 95)), 2),
        "warm_audio_frame_80ms_gen_p99_ms": round(float(np.percentile(warm_slot_ms, 99)), 2),
        "lfm3_male_ptbr_f0_hz": lfm3_f0,
        "lfm3_male_ptbr_f0_iqr_hz": lfm3_iqr,
        "conversational_probes": s2s_runs,
        "jarvis_short_clip_transcripts": transcripts,
        "peak_metal_mb": round(mx.get_peak_memory() / (1024**2), 1),
    }
    (lab_dir / "lfm3_ptbr_probe_results.json").write_text(json.dumps(report, indent=2, ensure_ascii=False), encoding="utf-8")
    print(json.dumps(report, indent=2, ensure_ascii=False))


if __name__ == "__main__":
    main()
