#!/usr/bin/env python3
"""Compare a provisioned local Whisper model on the same fixtures as live-asr-corpus."""
import base64
import importlib.util
import json
import os
from pathlib import Path
import resource
import sys
import tempfile
import time

os.environ["HF_HUB_OFFLINE"] = "1"
import mlx.core as mx
import numpy as np
from mlx_audio.stt import load

source = Path(__file__).with_name("live-asr-corpus.py")
spec = importlib.util.spec_from_file_location("wisd_corpus", source)
corpus = importlib.util.module_from_spec(spec)
spec.loader.exec_module(corpus)


def main():
    model_path = Path(sys.argv[1]).resolve(strict=True)
    model = load(str(model_path))
    rows = [json.loads(line) for line in Path(sys.argv[2]).read_text().splitlines()]
    cases = [row for row in rows if row["normalize_input"]]
    with tempfile.TemporaryDirectory() as directory:
        for index, row in enumerate(cases):
            reference = row["reference"]
            pcm = corpus.fixture(reference, row["voice"], (155, 190, 225)[(index // 3) % 3],
                                 row["variant"], Path(directory), index)
            waveform = np.frombuffer(base64.b64decode(pcm), dtype=np.float32)
            start = time.monotonic()
            result = model.generate(waveform, language="pt", temperature=0.0, return_timestamps=False,
                                    condition_on_previous_text=False, verbose=None)
            ms = (time.monotonic() - start) * 1000
            expected, actual = map(corpus.endurance.normalized, (reference, result.text))
            negations = {"nao", "não", "nunca", "jamais", "nem"}
            print(json.dumps({
                "model": model_path.name, "reference": reference, "transcript": result.text,
                "variant": row["variant"], "voice": row["voice"], "ms": round(ms, 1),
                "words": len(expected.split()), "word_edits": corpus.endurance.edits(expected.split(), actual.split()),
                "chars": len(expected), "char_edits": corpus.endurance.edits(expected, actual),
                "negation_loss": bool(set(expected.split()) & negations) and not bool(set(actual.split()) & negations),
                "active_mib": round(mx.get_active_memory() / 1024**2, 1),
                "peak_mib": round(mx.get_peak_memory() / 1024**2, 1),
                "worker_peak_rss_mib": round(resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / 1024**2, 1),
            }, ensure_ascii=False), flush=True)


if __name__ == "__main__":
    main()
