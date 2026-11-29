#!/usr/bin/env python3
"""Exercise the real local LFM3 worker with cached weights and no microphone."""
import base64
import json
import os
from pathlib import Path
import select
import subprocess
import sys
import time


def main():
    worker_path = Path(__file__).resolve().parents[1] / "WisdAILiveRuntime" / "live_server.py"
    env = {**os.environ, "HF_HUB_OFFLINE": "1"}
    with subprocess.Popen(
        [sys.argv[1], str(worker_path)],
        env=env,
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        bufsize=0,
    ) as worker:
        try:
            def receive():
                assert select.select([worker.stdout], [], [], 90)[0], "Worker response timed out"
                line = worker.stdout.readline()
                assert line, "Worker exited before replying"
                message = json.loads(line)
                assert message["op"] != "error", message
                return message

            def send(op, **fields):
                worker.stdin.write(json.dumps({"op": op, **fields}).encode() + b"\n")

            assert receive()["op"] == "ready"
            send("ping")
            device = receive()
            assert device["op"] == "pong", device

            send("load", engine="lfm3_mlx_q4")
            loaded = receive()
            assert loaded["op"] == "loaded", loaded

            send("cancel", turn_id="cancelled-fixture")
            assert receive()["op"] == "cancelled"
            send("process_text_turn", turn_id="cancelled-fixture", text="Bom dia.")
            cancelled = receive()
            assert cancelled["op"] == "turn_done" and cancelled["cancelled"], cancelled

            for turn in ("cold-request", "warm-request"):
                send(
                    "speak_clauses",
                    turn_id=turn,
                    clauses=["Bom dia. O sistema está pronto."],
                    language_name="Portuguese",
                )
                start = time.monotonic()
                chunks = 0
                while True:
                    message = receive()
                    assert message["turn_id"] == turn, message
                    if message["op"] == "turn_done":
                        break
                    assert message["op"] == "audio_chunk", message
                    samples = base64.b64decode(message["pcm_f32_b64"], validate=True)
                    assert samples and len(samples) % 4 == 0, message["op"]
                    chunks += 1
                assert chunks > 1 and not message["cancelled"], message
                print(
                    f"{turn}: {chunks} PCM chunks, first audio "
                    f"{message['first_audio_ms']:.1f} ms, total {(time.monotonic() - start)*1000:.1f} ms, "
                    f"peak Metal {message['peak_metal_mb']:.1f} MB",
                    flush=True,
                )

            send("shutdown")
            assert receive()["op"] == "bye"
            assert worker.wait(timeout=10) == 0
            print(f"PASS: {device['device_name']}, model loaded in {loaded['load_ms']:.1f} ms")
        finally:
            if worker.poll() is None:
                worker.kill()


if __name__ == "__main__":
    main()
