"""Translate a synthetic PCM fixture into requests to the real WisdAI voice worker."""
import json
import os
import subprocess
import sys
import time

python, worker = sys.argv[1:]
with subprocess.Popen([python, worker], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True,
                      env={**os.environ, "HF_HUB_OFFLINE": "1"}) as process:
    def send(op, **data):
        print(json.dumps(dict(op=op, **data)), file=process.stdin, flush=True)
    def receive():
        event = json.loads(process.stdout.readline())
        if event["op"] == "error":
            raise RuntimeError(event)
        return event

    assert receive()["op"] == "ready"
    send("load", engine="lfm3_mlx_q4")
    assert receive()["op"] == "loaded"
    print(json.dumps({"op": "ready"}), flush=True)
    for index, line in enumerate(sys.stdin):
        turn = str(index)
        start = time.monotonic()
        send("process_audio_turn", turn_id=turn, sample_rate=16000, language_name="Portuguese",
             engine="lfm3_mlx_q4", pcm_f32_b64=line.strip(),
             system_prompt="Você é Jarvis. Responda brevemente em português brasileiro.")
        text = None
        while True:
            event = receive()
            if event["op"] == "user_transcript":
                assert "ouvindo" in event["text"].casefold(), "The stimulus did not match the expected transcript"
                print(f"ASR sintético {1000 * (time.monotonic() - start):.0f} ms", file=sys.stderr, flush=True)
            elif event["op"] == "assistant_text":
                text = event["text"]
            elif event["op"] == "intent_complete":
                break
        assert text == "Sim, estou ouvindo. Pode falar.", text
        send("speak_clauses", turn_id=turn, clauses=[text], language_name="Portuguese")
        chunks = 0
        while True:
            event = receive()
            if event["op"] == "turn_done":
                assert not event["cancelled"]
                print(f"Metal {event['peak_metal_mb']:.1f} MiB", file=sys.stderr, flush=True)
                break
            assert event["op"] == "audio_chunk"
            print(json.dumps({"op": "audio", "pcm": event["pcm_f32_b64"]}), flush=True)
            chunks += 1
        assert chunks
        print(json.dumps({"op": "done"}), flush=True)
    send("shutdown")
    assert receive()["op"] == "bye"
