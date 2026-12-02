#!/usr/bin/env python3
"""Empirical MLX Apple Silicon benchmark of LiquidAI/LFM3-Audio-2B-MLX-4bit.

Tests pre-flight disk & license constraints, loads the 1.75 GB MLX-4bit checkpoint,
measures cold load time, peak Metal GPU memory (`mx.get_peak_memory()`), Portuguese
ASR on the JARVIS PT-BR clip, streaming PT-BR TTS (first audio frame time),
interleaved PT-BR Speech-to-Speech conversation, and native spoken tool calling.
"""

from __future__ import annotations

import json
import shutil
import time
import wave
from pathlib import Path

import mlx.core as mx
import numpy as np
from mlx_audio.sts import load_model


MODEL_ID = "LiquidAI/LFM3-Audio-2B-MLX-4bit"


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
    free_gb = shutil.disk_usage(lab_dir).free / (1024**3)
    if free_gb < 3.5:
        raise RuntimeError(f"Insufficient disk space ({free_gb:.2f} GB free < 3.5 GB threshold)")

    print(f"Pre-flight OK: {free_gb:.2f} GB free. Loading {MODEL_ID}...")
    mx.reset_peak_memory()
    t0 = time.perf_counter()
    model = load_model(MODEL_ID)
    load_s = time.perf_counter() - t0
    load_mem_mb = mx.get_active_memory() / (1024**2)
    print(f"Loaded in {load_s:.2f}s | active_metal_mb={load_mem_mb:.1f}")

    jarvis_wav = lab_dir / "processed_jarvis" / "normalized_24k" / (
        "Jarvis-(UCM)---Português-Brasileiro-2026-11-28-18-23-Olá!-Estou-à-sua-disposição.-O-que-vamos-fazer-h.wav"
    )
    results: dict = {
        "model_id": MODEL_ID,
        "load_seconds": round(load_s, 2),
        "load_active_metal_mb": round(load_mem_mb, 1),
        "tests": {},
    }

    # Test 1: PT-BR ASR on 10s slice of JARVIS PT-BR clip
    clip_10s = lab_dir / "test_jarvis_10s.wav"
    if jarvis_wav.exists():
        with wave.open(str(jarvis_wav), "rb") as wf:
            pcm = np.frombuffer(wf.readframes(24000 * 10), dtype=np.int16).astype(np.float32) / 32768.0
        save_wav(clip_10s, pcm, 24000)

        t_asr0 = time.perf_counter()
        out_asr = model.generate(
            audio=str(clip_10s),
            task="asr",
            language="Portuguese",
            max_new_tokens=160,
            temperature=0.0,
        )
        asr_ms = (time.perf_counter() - t_asr0) * 1000.0
        results["tests"]["ptbr_asr_10s"] = {
            "latency_ms": round(asr_ms, 1),
            "peak_metal_mb": round(mx.get_peak_memory() / (1024**2), 1),
            "text": out_asr.text,
        }
        print("ASR_10S:", results["tests"]["ptbr_asr_10s"])

    # Test 2: Streaming PT-BR TTS via stream_slots (measures true TTFT and first-audio-packet!)
    tts_inputs = model.processor.prepare(
        [
            {"role": "system", "content": "Perform TTS in Portuguese using a male voice."},
            {"role": "user", "content": "JARVIS, verifica o projeto WisdFin e pede ao Antigravity para corrigir os erros do backend."},
        ],
        sample_rate=16000,
    )
    codec = model.codec()
    t_stream0 = time.perf_counter()
    first_slot_ms = None
    first_audio_ms = None
    decoded_first_audio_ms = None
    tts_frames = []
    for token, codes in model.stream_slots(
        **tts_inputs,
        max_tokens=180,
        generation_mode="audio",
        audio_temperature=0.4,
        audio_top_k=0,
        audio_repetition_penalty=1.2,
    ):
        now_ms = (time.perf_counter() - t_stream0) * 1000.0
        if first_slot_ms is None:
            first_slot_ms = now_ms
        if codes is not None and codes[0].item() != model.config.audio_eos_code:
            tts_frames.append(codes)
            if first_audio_ms is None:
                first_audio_ms = now_ms
                first_pcm = codec.decode(codes[:, None])
                mx.eval(first_pcm)
                decoded_first_audio_ms = (time.perf_counter() - t_stream0) * 1000.0
    total_tts_ms = (time.perf_counter() - t_stream0) * 1000.0
    tts_codes = mx.stack(tts_frames, axis=-1) if tts_frames else mx.zeros((model.config.num_codebooks, 0), mx.int32)
    tts_pcm = codec.decode(tts_codes)
    mx.eval(tts_pcm)
    tts_wav = lab_dir / "lfm3_ptbr_tts_prompt.wav"
    tts_dur = save_wav(tts_wav, tts_pcm, 24000)
    results["tests"]["ptbr_tts_stream"] = {
        "first_slot_ms": round(first_slot_ms or 0.0, 1),
        "first_audio_token_ms": round(first_audio_ms or 0.0, 1),
        "first_decoded_audio_ms": round(decoded_first_audio_ms or 0.0, 1),
        "total_ms": round(total_tts_ms, 1),
        "audio_seconds": round(tts_dur, 2),
        "rtf": round((total_tts_ms / 1000.0) / max(tts_dur, 0.01), 3),
        "peak_metal_mb": round(mx.get_peak_memory() / (1024**2), 1),
    }
    print("TTS_STREAM:", results["tests"]["ptbr_tts_stream"])

    # Test 3: Spoken PT-BR Tool Calling (`tts_wav` -> model.generate with tools)
    tools = [
        {
            "type": "function",
            "function": {
                "name": "dispatch_agent_task",
                "description": "Dispatch an autonomous software engineering task on a WisdAI project.",
                "parameters": {
                    "type": "object",
                    "properties": {
                        "project_name": {"type": "string"},
                        "agent_provider": {"type": "string", "enum": ["codex", "antigravity", "claude"]},
                        "instruction": {"type": "string"},
                    },
                    "required": ["project_name", "instruction"],
                },
            },
        }
    ]
    t_tool0 = time.perf_counter()
    out_tool = model.generate(
        audio=str(tts_wav),
        task="sts",
        system_prompt="Respond in Brazilian Portuguese with function calls when the user requests work on a project, or interleaved text and audio.",
        tools=tools,
        max_new_tokens=160,
        temperature=0.0,
        generation_mode=None,
    )
    tool_ms = (time.perf_counter() - t_tool0) * 1000.0
    results["tests"]["ptbr_spoken_tool_call"] = {
        "latency_ms": round(tool_ms, 1),
        "text": out_tool.text,
        "has_audio": out_tool.audio is not None and len(out_tool.audio) > 0,
        "peak_metal_mb": round(mx.get_peak_memory() / (1024**2), 1),
    }
    print("TOOL_CALL:", results["tests"]["ptbr_spoken_tool_call"])

    # Test 4: Casual PT-BR S2S Interleaved reply (`clip_10s` -> interleaved PT-BR voice chat)
    if clip_10s.exists():
        t_s2s0 = time.perf_counter()
        out_s2s = model.generate(
            audio=str(clip_10s),
            task="sts",
            system_prompt="Você é o JARVIS, assistente técnico em português brasileiro. Responda apenas em português brasileiro com áudio e texto.",
            max_new_tokens=160,
            temperature=0.2,
            audio_temperature=0.6,
            audio_top_k=64,
            generation_mode="interleaved",
        )
        s2s_ms = (time.perf_counter() - t_s2s0) * 1000.0
        s2s_dur = save_wav(lab_dir / "lfm3_ptbr_sts_reply.wav", out_s2s.audio, 24000) if out_s2s.audio is not None and len(out_s2s.audio) > 0 else 0.0
        results["tests"]["ptbr_sts_interleaved"] = {
            "latency_ms": round(s2s_ms, 1),
            "audio_seconds": round(s2s_dur, 2),
            "text": out_s2s.text,
            "peak_metal_mb": round(mx.get_peak_memory() / (1024**2), 1),
        }
        print("STS_INTERLEAVED:", results["tests"]["ptbr_sts_interleaved"])

    out_path = lab_dir / "lfm3_mlx_results.json"
    out_path.write_text(json.dumps(results, indent=2, ensure_ascii=False), encoding="utf-8")
    print("DONE. Disk free GB:", round(shutil.disk_usage(lab_dir).free / (1024**3), 2))


if __name__ == "__main__":
    main()
