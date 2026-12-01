#!/usr/bin/env python3
"""Measure the installed Apple SpeechTranscriber on the paired PT-BR fixtures."""
from array import array
import base64
import importlib.util
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import wave

source = Path(__file__).with_name("live-asr-corpus.py")
spec = importlib.util.spec_from_file_location("wisd_corpus", source)
corpus = importlib.util.module_from_spec(spec)
assert spec.loader is not None
spec.loader.exec_module(corpus)


def main():
    rows = (json.loads(line) for line in Path(sys.argv[2]).read_text().splitlines())
    cases = [row for row in rows if row["normalize_input"]]
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        paths = []
        for index, row in enumerate(cases):
            fixture = corpus.fixture(row["reference"], row["voice"], (155, 190, 225)[(index // 3) % 3],
                                     row["variant"], root, index)
            pcm = array("f")
            pcm.frombytes(base64.b64decode(fixture))
            samples = array("h", (max(-32768, min(32767, round(value * 32768))) for value in pcm))
            path = root / f"{index:03d}.wav"
            with wave.open(str(path), "wb") as file:
                file.setparams((1, 2, 16000, 0, "NONE", "not compressed"))
                file.writeframes(samples.tobytes())
            paths.append(path)
        with subprocess.Popen([sys.argv[1], *paths], stdout=subprocess.PIPE, text=True) as child:
            assert child.stdout is not None
            count = 0
            for line in child.stdout:
                event = json.loads(line)
                row = cases[int(Path(event["file"]).stem)]
                expected, actual = map(corpus.endurance.normalized, (row["reference"], event["transcript"]))
                negations = {"nao", "não", "nunca", "jamais", "nem"}
                print(json.dumps({
                    "reference": row["reference"], "transcript": event["transcript"], "variant": row["variant"],
                    "ms": event["ms"], "words": len(expected.split()), "chars": len(expected),
                    "word_edits": corpus.endurance.edits(expected.split(), actual.split()),
                    "char_edits": corpus.endurance.edits(expected, actual),
                    "negation_loss": bool(set(expected.split()) & negations) and not bool(set(actual.split()) & negations),
                }, ensure_ascii=False), flush=True)
                count += 1
            assert child.wait() == 0 and count == len(cases)


if __name__ == "__main__":
    main()
