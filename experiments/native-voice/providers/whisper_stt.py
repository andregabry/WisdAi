"""Local Faster-Whisper STT provider with domain hotwords for PT-BR / EN."""

from __future__ import annotations

import io
import os
from pathlib import Path
import time
from typing import List, Optional

from faster_whisper import WhisperModel
import soundfile as sf

from .base import TranscriptSegment

DEFAULT_HOTWORDS = [
    "WisdAI",
    "WisdMeet",
    "WisdFin",
    "JARVIS",
    "Ultron BR",
    "Antigravity",
    "Codex",
    "Claude Code",
    "OpenJarvis",
]


class WhisperLocalSTTProvider:
    provider_id = "faster_whisper_int8_local"

    def __init__(self, model_size: str = "base") -> None:
        self.model_size = model_size
        self._model: Optional[WhisperModel] = None
        self.load_ms: Optional[float] = None

    def is_available(self) -> bool:
        cache_dir = Path.home() / ".cache/huggingface/hub"
        return any(cache_dir.glob(f"models--Systran--faster-whisper-{self.model_size}*"))

    def _ensure_model(self) -> WhisperModel:
        if self._model is not None:
            return self._model
        t0 = time.perf_counter()
        local_only = self.is_available()
        self._model = WhisperModel(
            self.model_size,
            device="cpu",
            compute_type="int8",
            cpu_threads=4,
            local_files_only=local_only,
        )
        self.load_ms = round((time.perf_counter() - t0) * 1000.0, 2)
        return self._model

    def transcribe_wav_bytes(
        self,
        wav_bytes: bytes,
        *,
        language: str = "pt",
        hotwords: Optional[List[str]] = None,
    ) -> TranscriptSegment:
        import numpy as np

        model = self._ensure_model()
        audio, sr = sf.read(io.BytesIO(wav_bytes), dtype="float32")
        if audio.ndim > 1:
            audio = np.mean(audio, axis=1).astype(np.float32)
        if sr != 16_000 and audio.size > 0:
            target_len = max(1, int(round(audio.size * (16_000.0 / float(sr)))))
            src_x = np.linspace(0.0, float(audio.size - 1), num=audio.size)
            dst_x = np.linspace(0.0, float(audio.size - 1), num=target_len)
            audio = np.interp(dst_x, src_x, audio).astype(np.float32)
        hw = list(hotwords or DEFAULT_HOTWORDS)
        lang_code = "en" if language.lower().startswith("en") else "pt"
        t0 = time.perf_counter()
        segments, info = model.transcribe(
            audio,
            language=lang_code,
            vad_filter=True,
            hotwords=", ".join(hw),
            beam_size=1,
            best_of=1,
        )
        text = " ".join(seg.text.strip() for seg in segments if seg.text.strip()).strip()
        latency_ms = round((time.perf_counter() - t0) * 1000.0, 2)
        return TranscriptSegment(
            text=text,
            language=getattr(info, "language", lang_code) or lang_code,
            latency_ms=latency_ms,
            provider_id=self.provider_id,
            hotwords_used=hw,
        )

    def transcribe_wav_file(
        self,
        path: str | os.PathLike[str],
        *,
        language: str = "pt",
        hotwords: Optional[List[str]] = None,
    ) -> TranscriptSegment:
        data = Path(path).read_bytes()
        return self.transcribe_wav_bytes(data, language=language, hotwords=hotwords)
