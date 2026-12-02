#!/usr/bin/env python3
"""Compare local ASR engines on a licensed human-speech manifest without saving audio."""
from array import array
import base64
import importlib.util
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import wave

ROOT = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("endurance", ROOT / "live-endurance.py")
endurance = importlib.util.module_from_spec(spec)
assert spec.loader is not None
spec.loader.exec_module(endurance)


def main():
    python, mode, manifest = sys.argv[1:4]
    manifest = Path(manifest).resolve(strict=True)
    records = json.loads(manifest.read_text())
    with tempfile.TemporaryDirectory() as work:
        paths = []
        for index, row in enumerate(records):
            original = (manifest.parent / row["file"]).resolve(strict=True)
            assert manifest.parent in original.parents
            pcm = Path(work) / f"{index:03d}.wav"
            subprocess.run(["/usr/bin/afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1",
                            str(original), str(pcm)], check=True)
            paths.append(pcm)
        if mode == "apple":
            result = subprocess.run([sys.argv[4], *paths], check=True, stdout=subprocess.PIPE, text=True)
            replies = [(row["transcript"], row["ms"]) for row in map(json.loads, result.stdout.splitlines())]
        elif mode == "whisper":
            from mlx_audio.stt import load
            import mlx.core as mx
            import numpy as np

            model = load(sys.argv[4])
            replies = []
            for path in paths:
                with wave.open(str(path), "rb") as audio:
                    waveform = np.frombuffer(audio.readframes(audio.getnframes()), dtype="<i2").astype(np.float32) / 32768
                start = time.monotonic()
                result = model.generate(waveform, language="pt", temperature=0.0, return_timestamps=False,
                                        condition_on_previous_text=False, verbose=None)
                replies.append((result.text, (time.monotonic() - start) * 1000))
            print(f"whisper_peak_mib={mx.get_peak_memory() / 1024**2:.1f}", file=sys.stderr)
        else:
            assert mode == "lfm3"
            replies = []
            with subprocess.Popen([python, str(ROOT.parent / "WisdAILiveRuntime/live_server.py")],
                                  stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as worker:
                def send(op, **fields):
                    print(json.dumps(dict(op=op, **fields)), file=worker.stdin, flush=True)

                def receive(op):
                    event = json.loads(worker.stdout.readline())
                    assert event["op"] == op, event["op"]
                    return event

                receive("ready")
                send("load")
                receive("loaded")
                for index, path in enumerate(paths):
                    with wave.open(str(path), "rb") as audio:
                        samples = array("h", audio.readframes(audio.getnframes()))
                    pcm = array("f", (sample / 32768 for sample in samples))
                    send("process_audio_turn", turn_id=str(index), language_name="Portuguese",
                         sample_rate=16000, pcm_f32_b64=base64.b64encode(pcm.tobytes()).decode(),
                         transcribe_only=True, normalize_input=True)
                    event = receive("user_transcript")
                    replies.append((event["text"], event["encode_ms"]))
                send("shutdown")
                receive("bye")
                assert worker.wait() == 0
        assert len(replies) == len(records)
        for row, (text, ms) in zip(records, replies):
            expected, actual = map(endurance.normalized, (row["reference"], text))
            print(json.dumps({
                "mode": mode, "file": row["file"], "word_edits": endurance.edits(expected.split(), actual.split()),
                "words": len(expected.split()), "char_edits": endurance.edits(expected, actual),
                "chars": len(expected), "ms": round(ms, 1),
            }), flush=True)


if __name__ == "__main__":
    main()
