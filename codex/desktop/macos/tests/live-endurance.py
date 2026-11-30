#!/usr/bin/env python3
"""Run one resident real LFM3 worker through PT-BR ASR, contextual replies and TTS."""
import argparse
import asyncio
from array import array
import base64
import json
from pathlib import Path
import re
import subprocess
import tempfile
import time
import unicodedata
import wave

ROOT = Path(__file__).resolve().parents[1]
PHRASES = [
    "JARVIS, você está me ouvindo?",
    "Hoje quero organizar as tarefas do projeto.",
    "O prazo combinado é sexta-feira.",
    "Qual foi o prazo que eu disse?",
    "Vamos falar de outro assunto. Quanto é dois mais três?",
]


def normalized(value):
    return " ".join(re.findall(r"\w+", unicodedata.normalize("NFC", value).casefold()))


def edits(a, b):
    row = list(range(len(b) + 1))
    for i, x in enumerate(a, 1):
        updated = [i]
        for j, y in enumerate(b, 1):
            updated.append(min(row[j] + 1, updated[-1] + 1, row[j - 1] + (x != y)))
        row = updated
    return row[-1]


def fixtures(quiet_gain):
    with tempfile.TemporaryDirectory(prefix="wisd-live-reference-") as directory:
        for index, text in enumerate(PHRASES):
            source = Path(directory) / f"{index}.aiff"
            output = source.with_suffix(".wav")
            subprocess.run(["/usr/bin/say", "-v", "Luciana", "-o", str(source), text], check=True)
            subprocess.run(["/usr/bin/afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1",
                            str(source), str(output)], check=True)
            with wave.open(str(output), "rb") as file:
                samples = array("h", file.readframes(file.getnframes()))
            gain = quiet_gain if index == 2 else 1
            pcm = array("f", (gain * sample / 32768 for sample in samples))
            yield text, base64.b64encode(pcm.tobytes()).decode()


def system_sample(pid):
    rss = subprocess.check_output(["ps", "-o", "rss=", "-p", str(pid)], text=True).strip()
    vm = subprocess.run(["sysctl", "-n", "kern.memorystatus_vm_pressure_level", "vm.swapusage"],
                        capture_output=True, text=True, check=False).stdout.strip().splitlines()
    return {"worker_rss_mib": round(int(rss) / 1024, 2), "macos": vm}


async def exercise(args):
    samples = list(fixtures(args.quiet_gain))
    worker = await asyncio.create_subprocess_exec(
        args.python, str(ROOT / "WisdAILiveRuntime/live_server.py"), stdin=asyncio.subprocess.PIPE,
        stdout=asyncio.subprocess.PIPE, limit=2**20
    )

    async def send(op, **kwargs):
        worker.stdin.write(json.dumps(dict(op=op, **kwargs)).encode() + b"\n")
        await worker.stdin.drain()

    async def receive():
        line = await asyncio.wait_for(worker.stdout.readline(), timeout=60)
        if not line:
            raise RuntimeError("worker closed")
        event = json.loads(line)
        if event["op"] in ("error", "turn_rejected"):
            raise RuntimeError(event)
        return event

    async def expect(op):
        event = await receive()
        assert event["op"] == op, (op, event)
        return event

    def scope(turn, stage, convo=None):
        return dict(turn_id=str(turn), session_id="endurance", conversation_id=convo or "chat-a",
                    generation_id=f"{turn}-{stage}", telemetry=True)

    def assert_scope(scope_fields, event):
        assert all(event.get(key) == value for key, value in scope_fields.items() if key != "telemetry"), event["op"]

    try:
        await expect("ready")
        await send("load")
        await expect("loaded")
        # A real worker must ignore both cancellation tokens with no assistant text or PCM.
        for cancelled in ("old-a", "old-b"):
            await send("cancel", turn_id=cancelled)
            await expect("cancelled")
        cancelled = scope("old-a", "cancel")
        await send("process_text_turn", **cancelled, text="Diga olá.")
        event = await expect("turn_done")
        assert_scope(cancelled, event)
        assert event["cancelled"]
        print(json.dumps({"check": "consecutive_cancellation", "passed": True}), flush=True)

        started = time.monotonic()
        turn = 0
        while turn < args.turns or time.monotonic() - started < args.minutes * 60:
            turn += 1
            if args.pressure_window and turn in (2, 4):
                await send("memory_pressure", warning=turn == 2)
                await asyncio.sleep(0.35)
            index = (turn - 1) % len(samples)
            reference, pcm = samples[index]
            convo = "chat-a" if turn % 8 < 4 else "chat-b"
            frame = scope(turn, "asr", convo)
            t0 = time.monotonic()
            await send("process_audio_turn", **frame, sample_rate=16000, language_name="Portuguese",
                       pcm_f32_b64=pcm,
                       context_summary="[Você]: O prazo combinado é sexta-feira.",
                       system_prompt="Você é JARVIS. Responda em português brasileiro com uma frase natural.")
            before = await expect("resources")
            assert_scope(frame, before)
            if args.pressure_window and turn in (2, 3):
                assert before["cache_limit_mib"] == 64
            asr_event = await expect("user_transcript")
            assert_scope(frame, asr_event)
            transcript = normalized(asr_event["text"])
            expected = normalized(reference)
            reply = ""
            while True:
                event = await receive()
                assert_scope(frame, event)
                if event["op"] == "assistant_text":
                    reply = event["text"]
                if event["op"] == "resources":
                    break
            assert reply
            if index == 3 and "prazo" in transcript:
                context_ok = "sexta" in normalized(reply)
            else:
                context_ok = None
            frame = scope(turn, "tts", convo)
            await send("speak_clauses", **frame, clauses=[reply], language_name="Portuguese")
            await expect("resources")
            chunks = 0
            ttfa = None
            while True:
                event = await receive()
                assert_scope(frame, event)
                if event["op"] == "audio_chunk":
                    assert event["chunk_index"] == chunks
                    if chunks == 0:
                        ttfa = (time.monotonic() - t0) * 1000
                    chunks += 1
                elif event["op"] == "turn_done":
                    assert not event["cancelled"]
                    break
            after = await expect("resources")
            assert_scope(frame, after)
            assert chunks > 0
            print(json.dumps({
                "turn": turn, "elapsed_s": round(time.monotonic() - started, 2), "fixture": index,
                "asr_ms": asr_event["encode_ms"], "first_pcm_ms": round(ttfa, 2), "chunks": chunks,
                "word_edits": edits(expected.split(), transcript.split()), "words": len(expected.split()),
                "char_edits": edits(expected, transcript), "chars": len(expected),
                "empty": not transcript, "context_ok": context_ok,
                "active_mib": after["active_mib"], "peak_mib": after["peak_mib"],
                "cache_mib": after["cache_mib"], "before_active_mib": before["active_mib"],
                "before_cache_mib": before["cache_mib"], "pending": after["pending"],
                **system_sample(worker.pid),
            }), flush=True)
            await asyncio.sleep(args.interval)
        await send("shutdown")
        await expect("bye")
        assert await worker.wait() == 0
        print(json.dumps({"check": "shutdown", "passed": True, "turns": turn,
                          "elapsed_s": round(time.monotonic() - started, 2)}), flush=True)
    finally:
        if worker.returncode is None:
            worker.terminate()
            await worker.wait()


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("python")
    parser.add_argument("--turns", type=int, default=100)
    parser.add_argument("--minutes", type=float, default=0)
    parser.add_argument("--interval", type=float, default=0)
    parser.add_argument("--quiet-gain", type=float, default=0.2)
    parser.add_argument("--pressure-window", action="store_true")
    asyncio.run(exercise(parser.parse_args()))
