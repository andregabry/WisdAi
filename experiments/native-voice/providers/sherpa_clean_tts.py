"""Clean C-API Sherpa-ONNX TTS provider with strict anti-female-fallback & acoustic analysis."""

from __future__ import annotations

import ctypes
import io
import os
from pathlib import Path
import re
import threading
import time
from typing import Any, Dict, List, Optional, Tuple
import wave

import numpy as np

from runtime.contracts import VoiceResolutionTruth
from .base import MaleVoiceUnavailableError, SynthesisResult


class _VitsCfg(ctypes.Structure):
    _fields_ = [
        ("model", ctypes.c_char_p),
        ("lexicon", ctypes.c_char_p),
        ("tokens", ctypes.c_char_p),
        ("data_dir", ctypes.c_char_p),
        ("noise_scale", ctypes.c_float),
        ("noise_scale_w", ctypes.c_float),
        ("length_scale", ctypes.c_float),
        ("dict_dir", ctypes.c_char_p),
    ]


class _MatchaCfg(ctypes.Structure):
    _fields_ = [
        ("acoustic_model", ctypes.c_char_p),
        ("vocoder", ctypes.c_char_p),
        ("lexicon", ctypes.c_char_p),
        ("tokens", ctypes.c_char_p),
        ("data_dir", ctypes.c_char_p),
        ("noise_scale", ctypes.c_float),
        ("length_scale", ctypes.c_float),
        ("dict_dir", ctypes.c_char_p),
    ]


class _KokoroCfg(ctypes.Structure):
    _fields_ = [
        ("model", ctypes.c_char_p),
        ("voices", ctypes.c_char_p),
        ("tokens", ctypes.c_char_p),
        ("data_dir", ctypes.c_char_p),
        ("length_scale", ctypes.c_float),
        ("dict_dir", ctypes.c_char_p),
        ("lexicon", ctypes.c_char_p),
        ("lang", ctypes.c_char_p),
    ]


class _KittenCfg(ctypes.Structure):
    _fields_ = [
        ("model", ctypes.c_char_p),
        ("voices", ctypes.c_char_p),
        ("tokens", ctypes.c_char_p),
        ("data_dir", ctypes.c_char_p),
        ("length_scale", ctypes.c_float),
    ]


class _ZipvoiceCfg(ctypes.Structure):
    _fields_ = [
        ("tokens", ctypes.c_char_p),
        ("encoder", ctypes.c_char_p),
        ("decoder", ctypes.c_char_p),
        ("vocoder", ctypes.c_char_p),
        ("data_dir", ctypes.c_char_p),
        ("lexicon", ctypes.c_char_p),
        ("feat_scale", ctypes.c_float),
        ("t_shift", ctypes.c_float),
        ("target_rms", ctypes.c_float),
        ("guidance_scale", ctypes.c_float),
    ]


class _PocketCfg(ctypes.Structure):
    _fields_ = [
        ("lm_flow", ctypes.c_char_p),
        ("lm_main", ctypes.c_char_p),
        ("encoder", ctypes.c_char_p),
        ("decoder", ctypes.c_char_p),
        ("text_conditioner", ctypes.c_char_p),
        ("vocab_json", ctypes.c_char_p),
        ("token_scores_json", ctypes.c_char_p),
        ("voice_embedding_cache_capacity", ctypes.c_int32),
    ]


class _SupertonicCfg(ctypes.Structure):
    _fields_ = [
        ("duration_predictor", ctypes.c_char_p),
        ("text_encoder", ctypes.c_char_p),
        ("vector_estimator", ctypes.c_char_p),
        ("vocoder", ctypes.c_char_p),
        ("tts_json", ctypes.c_char_p),
        ("unicode_indexer", ctypes.c_char_p),
        ("voice_style", ctypes.c_char_p),
    ]


class _ModelCfg(ctypes.Structure):
    _fields_ = [
        ("vits", _VitsCfg),
        ("num_threads", ctypes.c_int32),
        ("debug", ctypes.c_int32),
        ("provider", ctypes.c_char_p),
        ("matcha", _MatchaCfg),
        ("kokoro", _KokoroCfg),
        ("kitten", _KittenCfg),
        ("zipvoice", _ZipvoiceCfg),
        ("pocket", _PocketCfg),
        ("supertonic", _SupertonicCfg),
    ]


class _TtsCfg(ctypes.Structure):
    _fields_ = [
        ("model", _ModelCfg),
        ("rule_fsts", ctypes.c_char_p),
        ("max_num_sentences", ctypes.c_int32),
        ("rule_fars", ctypes.c_char_p),
        ("silence_scale", ctypes.c_float),
    ]


class _GeneratedAudio(ctypes.Structure):
    _fields_ = [
        ("samples", ctypes.POINTER(ctypes.c_float)),
        ("n", ctypes.c_int32),
        ("sample_rate", ctypes.c_int32),
    ]


class _GenCfg(ctypes.Structure):
    _fields_ = [
        ("silence_scale", ctypes.c_float),
        ("speed", ctypes.c_float),
        ("sid", ctypes.c_int32),
        ("reference_audio", ctypes.POINTER(ctypes.c_float)),
        ("reference_audio_len", ctypes.c_int32),
        ("reference_sample_rate", ctypes.c_int32),
        ("reference_text", ctypes.c_char_p),
        ("num_steps", ctypes.c_int32),
        ("extra", ctypes.c_char_p),
    ]


SUPERTONIC_SPEAKERS: Dict[str, Tuple[int, str]] = {
    "supertonic:f1": (0, "female"),
    "supertonic:f2": (1, "female"),
    "supertonic:f3": (2, "female"),
    "supertonic:f4": (3, "female"),
    "supertonic:f5": (4, "female"),
    "supertonic:m1": (5, "male"),
    "supertonic:m2": (6, "male"),
    "supertonic:m3": (7, "male"),
    "supertonic:m4": (8, "male"),
    "supertonic:m5": (9, "male"),
}

KOKORO_SPEAKERS: Dict[str, Tuple[int, str, str]] = {
    "af_bella": (2, "en-us", "female"),
    "af_heart": (3, "en-us", "female"),
    "af_nova": (7, "en-us", "female"),
    "am_fenrir": (14, "en-us", "male"),
    "am_michael": (16, "en-us", "male"),
    "am_onyx": (17, "en-us", "male"),
    "bf_emma": (21, "en-GB-x-rp", "female"),
    "bm_daniel": (24, "en-GB-x-rp", "male"),
    "bm_george": (26, "en-GB-x-rp", "male"),
    "bm_lewis": (27, "en-GB-x-rp", "male"),
    "pf_dora": (42, "pt-br", "female"),
    "pm_alex": (43, "pt-br", "male"),
    "pm_santa": (44, "pt-br", "male"),
}

_CLAUSE_SPLIT_RX = re.compile(r"(?<=[.!?;…])\s+")


def normalize_for_natural_speech(text: str, language: str = "pt-BR") -> str:
    """Normalizes technical tokens and formatting for fluid natural speech without markdown noise."""
    is_en = language.lower().startswith("en")
    out = re.sub(r"```[\s\S]*?```", " ", text or "")
    out = re.sub(r"`([^`]+)`", r"\1", out)
    out = re.sub(r"[#*_>|]+", " ", out)
    replacements = (
        ("WisdMeet", "Wisd Mit"),
        ("WisdFin", "Wisd Fin"),
        ("WisdAI", "Wisdai"),
        ("OpenJarvis", "Open Jarvis"),
        ("JARVIS", "Jarvis"),
        ("PT-BR", "português brasileiro" if not is_en else "Brazilian Portuguese"),
    )
    for src, dst in replacements:
        out = out.replace(src, dst)
    # Split long CamelCase code identifiers cleanly so G2P doesn't garble them
    out = re.sub(r"(?<=[a-z])(?=[A-Z])", " ", out)
    out = " ".join(out.split())
    return out.strip()


def split_conversational_clauses(text: str) -> List[str]:
    clean = " ".join((text or "").split()).strip()
    if not clean:
        return []
    parts = [p.strip() for p in _CLAUSE_SPLIT_RX.split(clean) if p.strip()]
    return parts or [clean]


def default_voice_root() -> Path:
    return Path(
        os.environ.get(
            "WISDAI_VOICE_ASSETS_DIR",
            str(Path.home() / "Library/Application Support/WisdAI/Voice"),
        )
    )


def estimate_f0_hz(samples: np.ndarray, sample_rate: int) -> Optional[float]:
    """Simple autocorrelation median F0 estimator over voiced frames (60..320 Hz)."""
    if samples.size < sample_rate // 10:
        return None
    frame_len = int(0.04 * sample_rate)
    hop = int(0.02 * sample_rate)
    min_lag = max(1, int(sample_rate / 320.0))
    max_lag = max(min_lag + 1, int(sample_rate / 65.0))
    f0s: List[float] = []
    for start in range(0, len(samples) - frame_len, hop):
        frame = samples[start : start + frame_len]
        rms = float(np.sqrt(np.mean(frame * frame)))
        if rms < 0.015:
            continue
        frame = frame - np.mean(frame)
        corr = np.correlate(frame, frame, mode="full")[frame_len - 1 :]
        if corr[0] <= 1e-8:
            continue
        window = corr[min_lag:max_lag]
        if window.size == 0:
            continue
        best_idx = int(np.argmax(window))
        peak_ratio = float(window[best_idx] / corr[0])
        if peak_ratio > 0.35:
            lag = min_lag + best_idx
            f0s.append(float(sample_rate) / float(lag))
    if not f0s:
        return None
    return float(np.median(np.array(f0s, dtype=np.float64)))


def analyze_wav_bytes(wav_bytes: bytes) -> Dict[str, Any]:
    with wave.open(io.BytesIO(wav_bytes), "rb") as wf:
        sr = wf.getframerate()
        nframes = wf.getnframes()
        raw = wf.readframes(nframes)
    arr = np.frombuffer(raw, dtype=np.int16).astype(np.float32) / 32767.0
    dur = len(arr) / float(sr) if sr else 0.0
    rms = float(np.sqrt(np.mean(arr * arr))) if arr.size else 0.0
    peak = float(np.max(np.abs(arr))) if arr.size else 0.0
    dc = float(np.mean(arr)) if arr.size else 0.0
    f0 = estimate_f0_hz(arr, sr)
    return {
        "sample_rate": sr,
        "duration_sec": round(dur, 3),
        "rms": round(rms, 4),
        "peak": round(peak, 4),
        "dc_offset": round(dc, 6),
        "f0_median_hz": round(f0, 1) if f0 is not None else None,
    }


class SherpaCleanTTSProvider:
    """Strict, zero-DSP clean neural TTS over WisdAI's native libsherpa-onnx-c-api.dylib."""

    provider_id = "sherpa_clean_local"

    def __init__(self, voice_root: Optional[Path] = None) -> None:
        self._root = voice_root or default_voice_root()
        self._lock = threading.Lock()
        self._lib: Any = None
        self._handles: Dict[str, Any] = {}

    def _lib_path(self) -> Optional[Path]:
        cands = sorted(self._root.glob("Runtimes/sherpa-onnx-*/**/libsherpa-onnx-c-api.dylib"))
        return cands[0] if cands else None

    def _supertonic_dir(self) -> Optional[Path]:
        for c in sorted(self._root.glob("Models/supertonic-*/*supertonic*")):
            if (c / "vocoder.int8.onnx").is_file():
                return c
        return None

    def _kokoro_dir(self) -> Optional[Path]:
        for c in sorted(self._root.glob("Models/kokoro-*/*kokoro*")):
            if (c / "model.int8.onnx").is_file():
                return c
        return None

    def is_available(self) -> bool:
        return bool(self._lib_path()) and (
            self._supertonic_dir() is not None or self._kokoro_dir() is not None
        )

    def _ensure_lib(self):
        if self._lib is not None:
            return self._lib
        lib_path = self._lib_path()
        if not lib_path:
            raise RuntimeError("libsherpa-onnx-c-api.dylib not found on disk.")
        lib = ctypes.CDLL(str(lib_path))
        lib.SherpaOnnxCreateOfflineTts.argtypes = [ctypes.POINTER(_TtsCfg)]
        lib.SherpaOnnxCreateOfflineTts.restype = ctypes.c_void_p
        lib.SherpaOnnxDestroyOfflineTts.argtypes = [ctypes.c_void_p]
        lib.SherpaOnnxOfflineTtsSampleRate.argtypes = [ctypes.c_void_p]
        lib.SherpaOnnxOfflineTtsSampleRate.restype = ctypes.c_int32
        lib.SherpaOnnxOfflineTtsGenerateWithConfig.argtypes = [
            ctypes.c_void_p,
            ctypes.c_char_p,
            ctypes.POINTER(_GenCfg),
            ctypes.c_void_p,
            ctypes.c_void_p,
        ]
        lib.SherpaOnnxOfflineTtsGenerateWithConfig.restype = ctypes.POINTER(_GeneratedAudio)
        lib.SherpaOnnxDestroyOfflineTtsGeneratedAudio.argtypes = [
            ctypes.POINTER(_GeneratedAudio)
        ]
        self._lib = lib
        return lib

    def _base_cfg(self) -> _TtsCfg:
        cfg = _TtsCfg()
        cfg.model.num_threads = 4
        cfg.model.debug = 0
        cfg.model.provider = b"cpu"
        cfg.max_num_sentences = 1
        cfg.silence_scale = 0.22
        cfg.model.vits.noise_scale = 0.667
        cfg.model.vits.noise_scale_w = 0.8
        cfg.model.vits.length_scale = 1.0
        cfg.model.matcha.noise_scale = 0.667
        cfg.model.matcha.length_scale = 1.0
        cfg.model.kokoro.length_scale = 1.0
        cfg.model.kitten.length_scale = 1.0
        cfg.model.zipvoice.feat_scale = 0.1
        cfg.model.zipvoice.t_shift = 0.5
        cfg.model.zipvoice.target_rms = 0.1
        cfg.model.zipvoice.guidance_scale = 1.0
        return cfg

    def _get_handle(self, key: str) -> Any:
        if key in self._handles:
            return self._handles[key]
        lib = self._ensure_lib()
        cfg = self._base_cfg()
        if key == "supertonic":
            st = self._supertonic_dir()
            if st is None:
                raise RuntimeError("Supertonic-3 ONNX model directory missing.")
            cfg.model.supertonic.duration_predictor = str(st / "duration_predictor.int8.onnx").encode()
            cfg.model.supertonic.text_encoder = str(st / "text_encoder.int8.onnx").encode()
            cfg.model.supertonic.vector_estimator = str(st / "vector_estimator.int8.onnx").encode()
            cfg.model.supertonic.vocoder = str(st / "vocoder.int8.onnx").encode()
            cfg.model.supertonic.tts_json = str(st / "tts.json").encode()
            cfg.model.supertonic.unicode_indexer = str(st / "unicode_indexer.bin").encode()
            cfg.model.supertonic.voice_style = str(st / "voice.bin").encode()
        elif key.startswith("kokoro:"):
            lang = key.split(":", 1)[1]
            kd = self._kokoro_dir()
            if kd is None:
                raise RuntimeError("Kokoro-82M ONNX model directory missing.")
            cfg.model.kokoro.model = str(kd / "model.int8.onnx").encode()
            cfg.model.kokoro.voices = str(kd / "voices.bin").encode()
            cfg.model.kokoro.tokens = str(kd / "tokens.txt").encode()
            cfg.model.kokoro.data_dir = str(kd / "espeak-ng-data").encode()
            cfg.model.kokoro.dict_dir = str(kd / "dict").encode()
            cfg.model.kokoro.lexicon = (
                f"{kd / 'lexicon-us-en.txt'},{kd / 'lexicon-gb-en.txt'}"
            ).encode()
            cfg.model.kokoro.lang = lang.encode()
        else:
            raise ValueError(f"Unsupported backend key: {key}")
        handle = lib.SherpaOnnxCreateOfflineTts(ctypes.byref(cfg))
        if not handle:
            raise RuntimeError(f"SherpaOnnxCreateOfflineTts returned NULL for {key}")
        self._handles[key] = handle
        return handle

    @staticmethod
    def resolve_voice_strict(
        *,
        requested_voice: str,
        required_gender: str,
        language: str,
    ) -> Tuple[str, str, int, str, str, bool, Optional[str]]:
        """Returns (engine, speaker_id, sid, lang_code, resolved_gender, fallback_occurred, reason)."""
        req = (requested_voice or "").strip()
        req_gender = (required_gender or "male").strip().lower()
        lang_low = (language or "pt-BR").strip().lower()

        if req in SUPERTONIC_SPEAKERS:
            sid, sp_gender = SUPERTONIC_SPEAKERS[req]
            if req_gender == "male" and sp_gender != "male":
                raise MaleVoiceUnavailableError(
                    f"Requested speaker '{req}' is '{sp_gender}', incompatible with required_gender='male'."
                )
            return ("supertonic_3", req, sid, "en" if lang_low.startswith("en") else "pt", sp_gender, False, None)

        if req in KOKORO_SPEAKERS:
            sid, klang, sp_gender = KOKORO_SPEAKERS[req]
            if lang_low == "pt-pt":
                raise RuntimeError("Kokoro-82M does not natively support pt-PT.")
            if req_gender == "male" and sp_gender != "male":
                raise MaleVoiceUnavailableError(
                    f"Requested speaker '{req}' is '{sp_gender}', incompatible with required_gender='male'."
                )
            return ("kokoro_82m", req, sid, klang, sp_gender, False, None)

        # Explicit alias or unmatched identifier: resolve strictly within required_gender or fail
        if req_gender == "male":
            if req.startswith("com.apple.") and "Luciana" in req:
                raise MaleVoiceUnavailableError(
                    "macOS Apple voice 'Luciana' is female; silent fallback to female blocked."
                )
            if lang_low.startswith("en") and req in ("persona:jarvis", "bm_george"):
                sid, klang, g = KOKORO_SPEAKERS["bm_george"]
                return ("kokoro_82m", "bm_george", sid, klang, g, False, None)
            if req in ("persona:jarvis", "jarvis_baritone_m4", "cedar", "auto"):
                return ("supertonic_3", "supertonic:m4", 8, "pt", "male", req != "supertonic:m4", f"resolved_alias:{req}->supertonic:m4")
            raise MaleVoiceUnavailableError(
                f"Voice '{req}' is unavailable on sherpa_clean_local for gender='male' and language='{language}'."
            )

        if lang_low == "pt-pt":
            return ("supertonic_3", "supertonic:f1", 0, "pt", "female", True, f"resolved_alias:{req}->supertonic:f1")
        return ("kokoro_82m", "pf_dora", 42, "pt-br", "female", req != "pf_dora", f"resolved_alias:{req}->pf_dora")

    def synthesize(
        self,
        text: str,
        *,
        requested_voice: str = "supertonic:m4",
        required_gender: str = "male",
        language: str = "pt-BR",
        speed: float = 1.0,
        flow_steps: int = 10,
        silence_scale: float = 0.22,
        inter_clause_pause_ms: int = 110,
    ) -> SynthesisResult:
        engine, speaker_id, sid, lang_code, sp_gender, fallback_occ, reason = self.resolve_voice_strict(
            requested_voice=requested_voice,
            required_gender=required_gender,
            language=language,
        )
        truth = VoiceResolutionTruth(
            requested_voice=requested_voice,
            configured_voice=speaker_id,
            loaded_voice=speaker_id,
            effective_voice=speaker_id,
            effective_engine=engine,
            effective_language=language,
            required_gender=required_gender,
            resolved_gender=sp_gender,
            fallback_occurred=fallback_occ,
            fallback_reason=reason,
        )
        truth.assert_strict_gender()

        clean_text = normalize_for_natural_speech(text, language=language)
        clauses = split_conversational_clauses(clean_text)
        if not clauses:
            raise ValueError("Cannot synthesize empty text.")

        lib = self._ensure_lib()
        handle_key = "supertonic" if engine == "supertonic_3" else f"kokoro:{lang_code}"
        handle = self._get_handle(handle_key)

        all_chunks: List[np.ndarray] = []
        sr = 44_100 if engine == "supertonic_3" else 24_000
        t0 = time.perf_counter()
        first_audio_ms: Optional[float] = None

        for idx, clause in enumerate(clauses):
            payload = f"<{lang_code}>{clause}</{lang_code}>" if engine == "supertonic_3" else clause
            gcfg = _GenCfg()
            gcfg.silence_scale = float(silence_scale)
            gcfg.speed = float(max(0.75, min(1.30, speed)))
            gcfg.sid = sid
            gcfg.num_steps = int(flow_steps) if engine == "supertonic_3" else 0
            with self._lock:
                ptr = lib.SherpaOnnxOfflineTtsGenerateWithConfig(
                    handle, payload.encode("utf-8"), ctypes.byref(gcfg), None, None
                )
                if not ptr:
                    raise RuntimeError(f"Sherpa-ONNX returned NULL for clause {idx}")
                try:
                    n = ptr.contents.n
                    sr = ptr.contents.sample_rate or int(lib.SherpaOnnxOfflineTtsSampleRate(handle))
                    chunk = np.ctypeslib.as_array(ptr.contents.samples, shape=(n,)).copy()
                finally:
                    lib.SherpaOnnxDestroyOfflineTtsGeneratedAudio(ptr)

            if first_audio_ms is None:
                first_audio_ms = (time.perf_counter() - t0) * 1000.0
            if chunk.size > 0:
                chunk = chunk - float(np.mean(chunk))
                all_chunks.append(chunk)
                if idx < len(clauses) - 1 and inter_clause_pause_ms > 0:
                    pause_n = int(sr * (inter_clause_pause_ms / 1000.0))
                    if pause_n > 0:
                        all_chunks.append(np.zeros(pause_n, dtype=np.float32))

        synth_ms = (time.perf_counter() - t0) * 1000.0
        merged = np.concatenate(all_chunks) if all_chunks else np.zeros(0, dtype=np.float32)
        pcm = (np.clip(merged, -0.98, 0.98) * 32767.0).astype(np.int16)
        buf = io.BytesIO()
        with wave.open(buf, "wb") as wf:
            wf.setnchannels(1)
            wf.setsampwidth(2)
            wf.setframerate(sr)
            wf.writeframes(pcm.tobytes())
        wav_bytes = buf.getvalue()
        dur_sec = len(pcm) / float(sr) if sr else 0.0
        rtf = (synth_ms / 1000.0) / max(0.05, dur_sec)
        metrics = analyze_wav_bytes(wav_bytes)
        metrics["clauses"] = len(clauses)
        metrics["flow_steps"] = flow_steps if engine == "supertonic_3" else 0
        metrics["speed"] = speed
        return SynthesisResult(
            wav_bytes=wav_bytes,
            sample_rate=sr,
            duration_sec=dur_sec,
            synth_ms=round(synth_ms, 2),
            first_audio_ms=round(first_audio_ms or synth_ms, 2),
            rtf=round(rtf, 3),
            truth=truth,
            metadata=metrics,
        )

    def shutdown(self) -> None:
        if self._lib is not None:
            for handle in self._handles.values():
                try:
                    self._lib.SherpaOnnxDestroyOfflineTts(handle)
                except Exception:
                    pass
        self._handles.clear()
