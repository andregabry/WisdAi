#!/usr/bin/env python3
"""Runnable interactive demo for WisdAI Native Speech-to-Speech & JARVIS Duplex Lab."""

from __future__ import annotations

import argparse
import asyncio
import json
from pathlib import Path
import sys

LAB_ROOT = Path(__file__).resolve().parent
if str(LAB_ROOT) not in sys.path:
    sys.path.insert(0, str(LAB_ROOT))

from providers.jarvis_candidates import CANDIDATES
from runtime.duplex_coordinator import NativeDuplexCoordinator


async def run_scripted_duplex(coord: NativeDuplexCoordinator, play_audio: bool) -> None:
    print("=== WisdAI Native Voice Lab — Scripted Duplex Demo ===")
    print("Initial Diagnostics:", json.dumps(coord.diagnostics_snapshot(), ensure_ascii=False, indent=2))

    # 1. Conversational greeting
    t1 = await coord.handle_user_utterance("Boa noite, Jarvis. Tudo operacional por aí?", play_audio=play_audio)
    print(f"\n[Turn 1 | {t1.action} | {t1.intent_kind}] User: {t1.user_text}")
    print(f"JARVIS ({t1.llm_mode}, first_audio={t1.first_audio_latency_ms}ms, F0={t1.audio_metrics.get('f0_hz')}Hz): {t1.assistant_text}")

    # 2. Hold-to-think hesitation
    t2 = await coord.handle_user_utterance("Então...", silence_ms=650.0, play_audio=False)
    print(f"\n[Turn 2 | {t2.action}] User: '{t2.user_text}' -> state={t2.state_after} (espera humana preservada)")

    # 3. Kick off non-blocking lateral inspection
    t3 = await coord.handle_user_utterance(
        "Audita o VoiceOrchestrator no projeto WisdAI e me avisa os símbolos principais",
        play_audio=play_audio,
    )
    print(f"\n[Turn 3 | {t3.action} | {t3.intent_kind} | lateral_running={t3.lateral_task_running}] User: {t3.user_text}")
    print(f"JARVIS (ack imediato, {t3.first_audio_latency_ms}ms): {t3.assistant_text}")

    # 4. Ask live status WHILE lateral task is running
    await asyncio.sleep(0.08)
    t4 = await coord.handle_user_utterance("Como está o andamento dessa leitura?", play_audio=play_audio)
    print(f"\n[Turn 4 (concorrente durante tool) | {t4.intent_kind} | lateral_running={t4.lateral_task_running}] User: {t4.user_text}")
    print(f"JARVIS: {t4.assistant_text}")

    # 5. Simulated barge-in interruption while assistant is marked speaking
    coord.is_speaking = True
    t5 = await coord.handle_user_utterance(
        "Inclua também o VoiceIdentityProfile na verificação",
        play_audio=play_audio,
    )
    print(f"\n[Turn 5 (Barge-in) | {t5.action} | interrupt_ms={t5.interruption_latency_ms}ms | {t5.intent_kind}] User: {t5.user_text}")
    print(f"JARVIS: {t5.assistant_text}")

    # 6. Wait for lateral OpenJarvis task to complete & emit natural spoken briefing
    final = await coord.openjarvis.wait_active(timeout=10.0)
    await asyncio.sleep(0.05)
    print("\n=== OpenJarvis Lateral Result ===")
    if final:
        print(f"Files inspected ({len(final.files_inspected)}): {final.files_inspected[:5]}")
        print(f"Symbols found: {final.symbols_found[:6]}")
    if coord.proactive_briefings:
        print(f"JARVIS Proactive Briefing: {coord.proactive_briefings[-1]}")
    print("\nFinal Diagnostics:", json.dumps(coord.diagnostics_snapshot(), ensure_ascii=False, indent=2))


async def run_cli_interactive(coord: NativeDuplexCoordinator, play_audio: bool) -> None:
    print("=== WisdAI Native Voice Lab — CLI Interativa Full-Duplex ===")
    print("Digite suas falas (ex.: 'Audita o módulo de voz no WisdAI', 'Como está andando?', 'Cancela a tarefa', 'sair'):\n")
    while True:
        try:
            line = await asyncio.to_thread(input, "Você> ")
        except EOFError:
            break
        txt = line.strip()
        if not txt or txt.lower() in ("sair", "exit", "quit"):
            break
        trace = await coord.handle_user_utterance(txt, play_audio=play_audio)
        if trace.assistant_text:
            print(f"JARVIS ({trace.first_audio_latency_ms}ms | {trace.state_after})> {trace.assistant_text}")
        else:
            print(f"[{trace.action} -> {trace.state_after}]")
        while coord.proactive_briefings:
            print(f"JARVIS [Briefing Lateral]> {coord.proactive_briefings.pop(0)}")


async def run_mic_interactive(coord: NativeDuplexCoordinator) -> None:
    if coord.audio is None or coord.stt is None:
        raise RuntimeError("Mic mode requires enable_audio_hardware=True and enable_whisper=True.")
    print("=== WisdAI Native Voice Lab — Microfone Real macOS (AVAudioEngine + FasterWhisper + Supertonic-3) ===")
    print("Fale normalmente no microfone. Pressione Ctrl+C para encerrar.\n")
    coord.audio.start_mic()
    try:
        while True:
            ev = await asyncio.to_thread(coord.audio.poll_event, 0.25)
            while coord.proactive_briefings:
                print(f"\nJARVIS [Briefing Lateral]> {coord.proactive_briefings.pop(0)}")
            if not ev:
                continue
            if ev.startswith("MIC_SEGMENT "):
                wav_path = ev.split(" ", 1)[1].strip()
                if coord.is_speaking:
                    barge_ms = coord.audio.stop_playback()
                    coord.is_speaking = False
                    coord.last_interruption_ms = barge_ms
                    print(f"[Barge-in hardware] stop={barge_ms}ms")
                seg = await asyncio.to_thread(coord.stt.transcribe_wav_file, wav_path, language=coord.candidate.language)
                if not seg.text:
                    continue
                print(f"\nVocê ({seg.latency_ms}ms STT)> {seg.text}")
                trace = await coord.handle_user_utterance(seg.text, play_audio=True)
                if trace.assistant_text:
                    print(f"JARVIS ({trace.first_audio_latency_ms}ms)> {trace.assistant_text}")
            elif ev == "PLAY_DONE":
                coord.is_speaking = False
    except KeyboardInterrupt:
        pass
    finally:
        coord.audio.stop_mic()


async def main_async(args: argparse.Namespace) -> int:
    coord = NativeDuplexCoordinator(
        lab_root=LAB_ROOT,
        workspace_root=Path(args.project_dir),
        candidate_id=args.candidate,
        use_llama_server=args.use_llm,
        enable_audio_hardware=(args.play or args.mode == "mic"),
        enable_whisper=(args.mode == "mic"),
    )
    await coord.start()
    try:
        if args.mode == "scripted-duplex":
            await run_scripted_duplex(coord, play_audio=args.play)
        elif args.mode == "cli":
            await run_cli_interactive(coord, play_audio=args.play)
        elif args.mode == "mic":
            await run_mic_interactive(coord)
    finally:
        await coord.stop()
    return 0


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="WisdAI Native Voice Lab Demo")
    parser.add_argument("--mode", choices=["scripted-duplex", "cli", "mic"], default="scripted-duplex")
    parser.add_argument("--candidate", choices=sorted(CANDIDATES.keys()), default="jarvis_baritone_m4")
    parser.add_argument("--project-dir", default="/Users/andregabry/Project/WisdAI/codex/desktop/macos")
    parser.add_argument("--play", action="store_true", help="Reproduzir áudio nos alto-falantes do Mac via AVAudioEngine")
    parser.add_argument("--use-llm", action="store_true", help="Iniciar llama-server Metal Qwen3-1.7B durante a demo")
    return parser.parse_args()


if __name__ == "__main__":
    raise SystemExit(asyncio.run(main_async(parse_args())))
