"""Python controller & lazy compiler for native macOS AVAudioEngine duplex IO."""

from __future__ import annotations

from pathlib import Path
import queue
import subprocess
import tempfile
import threading
import time
from typing import Optional


class MacOSAudioBridge:
    """Native macOS playback + microphone bridge with instant (< 5 ms) barge-in stop."""

    def __init__(self, lab_root: Path) -> None:
        self.lab_root = lab_root
        self.src = lab_root / "runtime/macos_audio_io.swift"
        self.bin = lab_root / ".build/macos_audio_io"
        self._proc: Optional[subprocess.Popen[str]] = None
        self._events: queue.Queue[str] = queue.Queue()
        self._temp_dir = Path(tempfile.mkdtemp(prefix="wisdai-lab-play-"))
        self._reader: Optional[threading.Thread] = None

    def ensure_compiled(self) -> Path:
        self.bin.parent.mkdir(parents=True, exist_ok=True)
        if not self.bin.exists() or self.bin.stat().st_mtime < self.src.stat().st_mtime:
            subprocess.run(
                [
                    "swiftc",
                    "-O",
                    "-framework",
                    "AVFoundation",
                    str(self.src),
                    "-o",
                    str(self.bin),
                ],
                check=True,
            )
        return self.bin

    def start(self) -> None:
        if self._proc is not None and self._proc.poll() is None:
            return
        exe = self.ensure_compiled()
        self._proc = subprocess.Popen(
            [str(exe)],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            bufsize=1,
        )
        self._reader = threading.Thread(target=self._read_stdout, daemon=True)
        self._reader.start()
        deadline = time.time() + 5.0
        while time.time() < deadline:
            try:
                ev = self._events.get(timeout=0.5)
                if ev == "READY":
                    return
                if ev.startswith("ERROR "):
                    raise RuntimeError(ev)
            except queue.Empty:
                continue
        raise RuntimeError("Timed out waiting for macos_audio_io READY")

    def _read_stdout(self) -> None:
        assert self._proc and self._proc.stdout
        for line in self._proc.stdout:
            s = line.strip()
            if s:
                self._events.put(s)

    def _send(self, cmd: str) -> None:
        if self._proc and self._proc.stdin and self._proc.poll() is None:
            self._proc.stdin.write(cmd + "\n")
            self._proc.stdin.flush()

    def play_wav_bytes(self, wav_bytes: bytes, label: str = "turn") -> Path:
        self.start()
        p = self._temp_dir / f"{label}_{int(time.time() * 1000)}.wav"
        p.write_bytes(wav_bytes)
        self._send(f"PLAY_WAV {p}")
        return p

    def stop_playback(self) -> float:
        t0 = time.perf_counter()
        self._send("STOP")
        deadline = time.perf_counter() + 0.5
        while time.perf_counter() < deadline:
            try:
                ev = self._events.get(timeout=0.05)
                if ev.startswith("PLAY_STOPPED "):
                    return float(ev.split()[1])
                self._events.put(ev)
            except queue.Empty:
                break
        return round((time.perf_counter() - t0) * 1000.0, 3)

    def start_mic(self) -> None:
        self.start()
        self._send("START_MIC")

    def stop_mic(self) -> None:
        self._send("STOP_MIC")

    def poll_event(self, timeout: float = 0.1) -> Optional[str]:
        try:
            return self._events.get(timeout=timeout)
        except queue.Empty:
            return None

    def close(self) -> None:
        try:
            self._send("QUIT")
            if self._proc is not None:
                self._proc.wait(timeout=2.0)
        except Exception:
            if self._proc is not None:
                self._proc.kill()
        finally:
            self._proc = None
            for f in self._temp_dir.glob("*"):
                try:
                    f.unlink()
                except OSError:
                    pass
            try:
                self._temp_dir.rmdir()
            except OSError:
                pass
