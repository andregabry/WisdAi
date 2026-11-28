"""Honest probe & adapter for Expressive MLX / Native S2S architectures (Qwen3-TTS, Chatterbox, Moshi)."""

from __future__ import annotations

from dataclasses import dataclass
import importlib.util
from pathlib import Path
import shutil
from typing import Dict, List


@dataclass(frozen=True)
class OptionalRuntimeProbe:
    engine_id: str
    installed: bool
    model_cached: bool
    supports_pt_br: bool
    estimated_disk_gb: float
    estimated_ram_gb: float
    license_name: str
    reason_unavailable: str


def _cached_hf_repo(repo_substring: str) -> bool:
    hub = Path.home() / ".cache/huggingface/hub"
    if not hub.is_dir():
        return False
    return any(repo_substring.lower() in p.name.lower() for p in hub.glob("models--*"))


def probe_nextgen_runtimes() -> Dict[str, OptionalRuntimeProbe]:
    has_mlx = importlib.util.find_spec("mlx") is not None
    has_mlx_audio = importlib.util.find_spec("mlx_audio") is not None
    has_moshi_mlx = importlib.util.find_spec("moshi_mlx") is not None
    has_chatterbox = importlib.util.find_spec("chatterbox") is not None
    has_qwen_tts = importlib.util.find_spec("qwen_tts") is not None
    free_gb = round(shutil.disk_usage("/").free / (1024**3), 1)

    return {
        "qwen3_tts_1_7b_voicedesign_mlx": OptionalRuntimeProbe(
            engine_id="qwen3_tts_1_7b_voicedesign_mlx",
            installed=has_mlx and (has_mlx_audio or has_qwen_tts),
            model_cached=_cached_hf_repo("Qwen3-TTS"),
            supports_pt_br=True,
            estimated_disk_gb=3.1,
            estimated_ram_gb=8.5,
            license_name="Apache-2.0",
            reason_unavailable=(
                f"Pacote mlx/mlx-audio não instalado no venv e peso VoiceDesign (~3.1 GB MLX 8-bit / ~2.1 GB 5-bit) "
                f"requer autorização explícita de download (SSD livre atual: {free_gb} GB)."
            ),
        ),
        "chatterbox_multilingual_mlx": OptionalRuntimeProbe(
            engine_id="chatterbox_multilingual_mlx",
            installed=(has_mlx and has_mlx_audio) or has_chatterbox,
            model_cached=_cached_hf_repo("chatterbox"),
            supports_pt_br=True,
            estimated_disk_gb=2.6,
            estimated_ram_gb=6.5,
            license_name="MIT",
            reason_unavailable=(
                f"chatterbox/mlx-audio ausente no venv e pesos multilíngues requerem download autorizado (SSD livre: {free_gb} GB)."
            ),
        ),
        "kyutai_moshi_mlx_q4": OptionalRuntimeProbe(
            engine_id="kyutai_moshi_mlx_q4",
            installed=has_mlx and has_moshi_mlx,
            model_cached=_cached_hf_repo("moshi"),
            supports_pt_br=False,
            estimated_disk_gb=5.2,
            estimated_ram_gb=12.0,
            license_name="CC-BY-4.0 / Apache-2.0",
            reason_unavailable=(
                "moshi_mlx ausente, pesos moshiko-mlx-q4 (~5.2 GB) inviáveis sem mais espaço/RAM em Mac 8 GB "
                "e modelo upstream oficial é exclusivamente em inglês (sem PT-BR nativo)."
            ),
        ),
        "nvidia_personaplex_7b": OptionalRuntimeProbe(
            engine_id="nvidia_personaplex_7b",
            installed=False,
            model_cached=_cached_hf_repo("personaplex"),
            supports_pt_br=False,
            estimated_disk_gb=15.0,
            estimated_ram_gb=16.0,
            license_name="NVIDIA Open Model License (pesos) / MIT (código)",
            reason_unavailable=(
                "Exige GPU CUDA ~14-17 GB VRAM (ou quantização pesada), não tem runtime oficial MLX Apple Silicon "
                "nem suporte nativo a PT-BR."
            ),
        ),
        "minicpm_o_4_5": OptionalRuntimeProbe(
            engine_id="minicpm_o_4_5",
            installed=False,
            model_cached=_cached_hf_repo("MiniCPM-o"),
            supports_pt_br=False,
            estimated_disk_gb=6.5,
            estimated_ram_gb=16.0,
            license_name="Apache-2.0",
            reason_unavailable=(
                "Fala full-duplex Omni-Flow oficial restrita a inglês e chinês; variante MLX 4-bit recomenda >= 16 GB RAM."
            ),
        ),
    }
