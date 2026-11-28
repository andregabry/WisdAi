#!/usr/bin/env python3
"""Real empirical benchmark runner for WisdAI Native Voice Lab (zero fabricated metrics)."""

from __future__ import annotations

import argparse
import asyncio
import json
from pathlib import Path
import platform
import shutil
import subprocess
import sys
import time
from typing import Any, Dict, List

import psutil

LAB_ROOT = Path(__file__).resolve().parent.parent
if str(LAB_ROOT) not in sys.path:
    sys.path.insert(0, str(LAB_ROOT))

from providers.jarvis_candidates import CANDIDATES, list_ptbr_immediate_candidates
from providers.mlx_audio_adapter import probe_nextgen_runtimes
from providers.sherpa_clean_tts import SherpaCleanTTSProvider
from providers.whisper_stt import WhisperLocalSTTProvider
from runtime.audio_bridge import MacOSAudioBridge
from runtime.duplex_coordinator import NativeDuplexCoordinator
from runtime.jarvis_brain import JarvisConversationalBrain


def collect_hardware_profile() -> Dict[str, Any]:
    mem_bytes = psutil.virtual_memory().total
    disk = shutil.disk_usage("/")
    return {
        "cpu_brand": subprocess.check_output(["sysctl", "-n", "machdep.cpu.brand_string"], text=True).strip(),
        "ram_bytes": mem_bytes,
        "ram_gb": round(mem_bytes / (1024**3), 2),
        "cores_total": psutil.cpu_count(logical=True),
        "disk_free_gb": round(disk.free / (1024**3), 2),
        "macos_version": platform.mac_ver()[0],
        "arch": platform.machine(),
    }


def benchmark_candidates_and_export_samples(tts: SherpaCleanTTSProvider, samples_dir: Path) -> List[Dict[str, Any]]:
    samples_dir.mkdir(parents=True, exist_ok=True)
    pt_phrases = {
        "01_intro": "Boa noite. Todos os sensores locais do WisdAI estão estáveis e sigo acompanhando você sem interrupções.",
        "02_lateral_brief": "Concluí a inspeção do VoiceOrchestrator na branch principal. A captura contínua está preservada e não há fallback feminino ativo.",
    }
    en_phrase = "Good evening. All local systems in Wisd AI are operational and continuous listening is active."

    results: List[Dict[str, Any]] = []
    # PT-BR male candidates
    for cand in list_ptbr_immediate_candidates():
        turn_metrics = []
        for tag, text in pt_phrases.items():
            res = tts.synthesize(
                text,
                requested_voice=cand.speaker_id,
                required_gender=cand.gender,
                language=cand.language,
                speed=cand.speed,
                flow_steps=cand.flow_steps,
                silence_scale=cand.silence_scale,
                inter_clause_pause_ms=cand.inter_clause_pause_ms,
            )
            out_path = samples_dir / f"{cand.candidate_id}_{tag}.wav"
            out_path.write_bytes(res.wav_bytes)
            turn_metrics.append(
                {
                    "clip": out_path.name,
                    "sample_rate": res.sample_rate,
                    "duration_sec": res.duration_sec,
                    "synth_ms": res.synth_ms,
                    "first_audio_ms": res.first_audio_ms,
                    "rtf": res.rtf,
                    **res.metadata,
                }
            )
        avg_f0 = [m["f0_median_hz"] for m in turn_metrics if m.get("f0_median_hz") is not None]
        results.append(
            {
                "candidate_id": cand.candidate_id,
                "display_name": cand.display_name,
                "engine": cand.engine,
                "speaker_id": cand.speaker_id,
                "language": cand.language,
                "license": cand.license_name,
                "f0_mean_hz": round(sum(avg_f0) / len(avg_f0), 1) if avg_f0 else None,
                "clips": turn_metrics,
            }
        )

    # EN-GB reference for comparison
    en_cand = CANDIDATES["jarvis_en_bm_george"]
    en_res = tts.synthesize(
        en_phrase,
        requested_voice=en_cand.speaker_id,
        required_gender=en_cand.gender,
        language=en_cand.language,
        speed=en_cand.speed,
        flow_steps=en_cand.flow_steps,
        silence_scale=en_cand.silence_scale,
        inter_clause_pause_ms=en_cand.inter_clause_pause_ms,
    )
    en_path = samples_dir / f"{en_cand.candidate_id}_01_ref.wav"
    en_path.write_bytes(en_res.wav_bytes)
    results.append(
        {
            "candidate_id": en_cand.candidate_id,
            "display_name": en_cand.display_name,
            "engine": en_cand.engine,
            "speaker_id": en_cand.speaker_id,
            "language": en_cand.language,
            "license": en_cand.license_name,
            "f0_mean_hz": en_res.metadata.get("f0_median_hz"),
            "clips": [
                {
                    "clip": en_path.name,
                    "sample_rate": en_res.sample_rate,
                    "duration_sec": en_res.duration_sec,
                    "synth_ms": en_res.synth_ms,
                    "first_audio_ms": en_res.first_audio_ms,
                    "rtf": en_res.rtf,
                    **en_res.metadata,
                }
            ],
        }
    )
    return results


def benchmark_whisper_stt(tts: SherpaCleanTTSProvider) -> Dict[str, Any]:
    stt = WhisperLocalSTTProvider()
    if not stt.is_available():
        return {"available": False, "reason": "faster-whisper-base not cached"}
    phrase = "Estou auditando os arquivos do projeto WisdMeet usando Antigravity e Codex."
    synth = tts.synthesize(phrase, requested_voice="supertonic:m4", required_gender="male", language="pt-BR")
    seg1 = stt.transcribe_wav_bytes(synth.wav_bytes, language="pt")
    seg2 = stt.transcribe_wav_bytes(synth.wav_bytes, language="pt")
    return {
        "available": True,
        "provider_id": stt.provider_id,
        "load_ms": stt.load_ms,
        "cold_transcribe_ms": seg1.latency_ms,
        "warm_transcribe_ms": seg2.latency_ms,
        "transcript": seg2.text,
    }


def benchmark_llama_server() -> Dict[str, Any]:
    brain = JarvisConversationalBrain(use_llama_server=True)
    proc = psutil.Process()
    rss_before_mb = round(proc.memory_info().rss / (1024**2), 1)
    try:
        boot_ms = brain.start(timeout_sec=35.0)
        llama_rss_mb = round(psutil.Process(brain.pid).memory_info().rss / (1024**2), 1) if brain.pid else 0.0
        r1 = brain.reply(
            user_text="Auditoria concluída no WisdMeet.",
            grounding_facts={
                "tool": "execute_agent_task",
                "files": ["MeetSessionController.swift", "AudioPipeline.swift"],
                "symbols": ["MeetSessionCoordinator", "JitterBudget"],
                "branch": "main",
            },
        )
        r2 = brain.reply(user_text="Perfeito, resumo rápido por favor.")
        return {
            "available": True,
            "engine": brain.engine_label,
            "boot_ms": boot_ms,
            "llama_rss_mb": llama_rss_mb,
            "host_rss_mb": rss_before_mb,
            "turn1_ttft_ms": r1["ttft_ms"],
            "turn1_total_ms": r1["total_ms"],
            "turn1_text": r1["text"],
            "turn2_ttft_ms": r2["ttft_ms"],
            "turn2_total_ms": r2["total_ms"],
            "turn2_text": r2["text"],
        }
    finally:
        brain.stop()


async def benchmark_duplex_and_bargein(samples_dir: Path) -> Dict[str, Any]:
    coord = NativeDuplexCoordinator(
        lab_root=LAB_ROOT,
        workspace_root=Path("/Users/andregabry/Project/WisdAI/codex/desktop/macos"),
        candidate_id="jarvis_baritone_m4",
        use_llama_server=False,
        enable_audio_hardware=True,
        enable_whisper=False,
    )
    await coord.start()
    try:
        # Warm up Supertonic once before measuring concurrent turn latency
        coord._synthesize_for_candidate("Canal pronto.")
        t3 = await coord.handle_user_utterance("Analise o VoiceOrchestrator e me avise", synthesize_reply=True, play_audio=False)
        await asyncio.sleep(0.25)
        t4 = await coord.handle_user_utterance("Como está o andamento agora?", synthesize_reply=True, play_audio=False)

        # Measure real hardware playback stop latency via macos_audio_io AVAudioPlayerNode
        sample_wav = samples_dir / "jarvis_baritone_m4_01_intro.wav"
        assert coord.audio is not None
        coord.audio.play_wav_bytes(sample_wav.read_bytes(), label="barge_probe")
        await asyncio.sleep(0.15)
        hw_barge_ms = coord.audio.stop_playback()

        final = await coord.openjarvis.wait_active(timeout=10.0)
        return {
            "non_blocking_ack_ms": t3.first_audio_latency_ms,
            "concurrent_status_while_running_ms": t4.first_audio_latency_ms,
            "concurrent_status_saw_active_task": t4.lateral_task_running,
            "hardware_barge_in_stop_ms": hw_barge_ms,
            "lateral_files_inspected": len(final.files_inspected) if final else 0,
            "lateral_elapsed_ms": final.elapsed_ms if final else 0.0,
            "proactive_briefing": coord.proactive_briefings[-1] if coord.proactive_briefings else "",
            "python_rss_mb": round(psutil.Process().memory_info().rss / (1024**2), 1),
        }
    finally:
        await coord.stop()


def main() -> int:
    parser = argparse.ArgumentParser(description="WisdAI Native Voice Benchmarks")
    parser.add_argument("--candidate-samples", action="store_true", help="Also run STT, LLM, and duplex benchmarks")
    args = parser.parse_args()

    samples_dir = LAB_ROOT / "samples"
    out_json = LAB_ROOT / "benchmarks/latest_results.json"

    tts = SherpaCleanTTSProvider()
    t0 = time.perf_counter()
    candidates = benchmark_candidates_and_export_samples(tts, samples_dir)
    tts_bench_ms = round((time.perf_counter() - t0) * 1000.0, 1)

    report: Dict[str, Any] = {
        "hardware": collect_hardware_profile(),
        "candidates": candidates,
        "tts_total_bench_ms": tts_bench_ms,
        "nextgen_runtime_probes": {
            k: v.__dict__ for k, v in probe_nextgen_runtimes().items()
        },
    }

    if args.candidate_samples or True:
        report["whisper_stt"] = benchmark_whisper_stt(tts)
        report["llama_qwen3"] = benchmark_llama_server()
        tts.shutdown()
        report["duplex_and_bargein"] = asyncio.run(benchmark_duplex_and_export(samples_dir))
    else:
        tts.shutdown()

    out_json.write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8")
    print(json.dumps(report, ensure_ascii=False, indent=2))
    return 0


async def benchmark_duplex_and_export(samples_dir: Path) -> Dict[str, Any]:
    return await benchmark_duplex_and_bargein(samples_dir)


if __name__ == "__main__":
    raise SystemExit(main())
