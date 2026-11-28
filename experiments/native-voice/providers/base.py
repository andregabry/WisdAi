"""Strict voice provider contracts: zero silent male->female fallbacks."""

from __future__ import annotations

from dataclasses import dataclass, field
from typing import Any, Dict, List, Optional, Protocol

from runtime.contracts import VoiceResolutionTruth


class MaleVoiceUnavailableError(RuntimeError):
    """Raised whenever a male voice is requested but incompatible or unavailable on that engine."""


@dataclass(frozen=True)
class SynthesisResult:
    wav_bytes: bytes
    sample_rate: int
    duration_sec: float
    synth_ms: float
    first_audio_ms: float
    rtf: float
    truth: VoiceResolutionTruth
    metadata: Dict[str, Any] = field(default_factory=dict)

    @property
    def samples_count(self) -> int:
        return int(round(self.duration_sec * self.sample_rate))


class SpeechTTSProvider(Protocol):
    provider_id: str

    def is_available(self) -> bool:
        ...

    def synthesize(
        self,
        text: str,
        *,
        requested_voice: str,
        required_gender: str = "male",
        language: str = "pt-BR",
        speed: float = 1.0,
        flow_steps: int = 8,
        silence_scale: float = 0.20,
    ) -> SynthesisResult:
        ...


@dataclass(frozen=True)
class TranscriptSegment:
    text: str
    language: str
    latency_ms: float
    provider_id: str
    hotwords_used: List[str] = field(default_factory=list)


class SpeechSTTProvider(Protocol):
    provider_id: str

    def is_available(self) -> bool:
        ...

    def transcribe_wav_bytes(
        self,
        wav_bytes: bytes,
        *,
        language: str = "pt",
        hotwords: Optional[List[str]] = None,
    ) -> TranscriptSegment:
        ...
