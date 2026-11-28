"""Male JARVIS PT-BR candidate catalog (Tier 1 immediate local + Tier 2 MLX Expressive)."""

from __future__ import annotations

from dataclasses import dataclass
from typing import Dict, List


@dataclass(frozen=True)
class JarvisCandidateProfile:
    candidate_id: str
    display_name: str
    engine: str
    speaker_id: str
    gender: str
    language: str
    tier: str
    license_name: str
    speed: float
    flow_steps: int
    silence_scale: float
    inter_clause_pause_ms: int
    min_ram_gb: int
    voice_design_prompt: str
    description: str


CANDIDATES: Dict[str, JarvisCandidateProfile] = {
    "jarvis_baritone_m4": JarvisCandidateProfile(
        candidate_id="jarvis_baritone_m4",
        display_name="JARVIS Barítono Equilibrado (Supertonic-3 M4)",
        engine="supertonic_3",
        speaker_id="supertonic:m4",
        gender="male",
        language="pt-BR",
        tier="tier1_immediate_8gb",
        license_name="MIT (modelo) + Apache-2.0 (sherpa-onnx)",
        speed=1.00,
        flow_steps=10,
        silence_scale=0.22,
        inter_clause_pause_ms=110,
        min_ram_gb=8,
        voice_design_prompt="",
        description="Timbre masculino claro e articulado (~118 Hz), 44.1 kHz, fluxo ágil para turnos interativos e prosódia executiva sem artefatos DSP.",
    ),
    "jarvis_calm_m3": JarvisCandidateProfile(
        candidate_id="jarvis_calm_m3",
        display_name="JARVIS Mentor Sereno (Supertonic-3 M3)",
        engine="supertonic_3",
        speaker_id="supertonic:m3",
        gender="male",
        language="pt-BR",
        tier="tier1_immediate_8gb",
        license_name="MIT (modelo) + Apache-2.0 (sherpa-onnx)",
        speed=0.98,
        flow_steps=8,
        silence_scale=0.22,
        inter_clause_pause_ms=120,
        min_ram_gb=8,
        voice_design_prompt="",
        description="Timbre masculino grave (~97 Hz) calibrado em 8 passos para estabilidade fonética em PT-BR e cadência reflexiva.",
    ),
    "jarvis_crisp_m1": JarvisCandidateProfile(
        candidate_id="jarvis_crisp_m1",
        display_name="JARVIS Assistente Ágil (Supertonic-3 M1)",
        engine="supertonic_3",
        speaker_id="supertonic:m1",
        gender="male",
        language="pt-BR",
        tier="tier1_immediate_8gb",
        license_name="MIT (modelo) + Apache-2.0 (sherpa-onnx)",
        speed=1.00,
        flow_steps=10,
        silence_scale=0.21,
        inter_clause_pause_ms=105,
        min_ram_gb=8,
        voice_design_prompt="",
        description="Voz masculina mais leve e articulada (~138 Hz) do Supertonic-3, dicção ágil para trocas conversacionais rápidas.",
    ),
    "jarvis_warm_m5": JarvisCandidateProfile(
        candidate_id="jarvis_warm_m5",
        display_name="JARVIS Executivo Maduro (Supertonic-3 M5)",
        engine="supertonic_3",
        speaker_id="supertonic:m5",
        gender="male",
        language="pt-BR",
        tier="tier1_immediate_8gb",
        license_name="MIT (modelo) + Apache-2.0 (sherpa-onnx)",
        speed=1.01,
        flow_steps=10,
        silence_scale=0.21,
        inter_clause_pause_ms=115,
        min_ram_gb=8,
        voice_design_prompt="",
        description="Barítono profundo e encorpado (~94 Hz), presença vocal firme para explicações técnicas longas em português brasileiro.",
    ),
    "jarvis_kokoro_alex": JarvisCandidateProfile(
        candidate_id="jarvis_kokoro_alex",
        display_name="JARVIS Alternativo Kokoro (pm_alex)",
        engine="kokoro_82m",
        speaker_id="pm_alex",
        gender="male",
        language="pt-BR",
        tier="tier1_immediate_8gb",
        license_name="Apache-2.0 (Kokoro-82M int8)",
        speed=1.02,
        flow_steps=0,
        silence_scale=0.20,
        inter_clause_pause_ms=110,
        min_ram_gb=8,
        voice_design_prompt="",
        description="Voz masculina neural alternativa em 24 kHz (~130 Hz), útil para contraste direto com Supertonic-3 no mesmo pipeline.",
    ),
    "jarvis_en_bm_george": JarvisCandidateProfile(
        candidate_id="jarvis_en_bm_george",
        display_name="JARVIS Referência Britânica EN (Kokoro bm_george)",
        engine="kokoro_82m",
        speaker_id="bm_george",
        gender="male",
        language="en",
        tier="tier1_reference_en",
        license_name="Apache-2.0 (Kokoro-82M int8)",
        speed=1.00,
        flow_steps=0,
        silence_scale=0.20,
        inter_clause_pause_ms=110,
        min_ram_gb=8,
        voice_design_prompt="",
        description="Referência masculina britânica em inglês para comparação de personalidade vocal (não usar em PT-BR).",
    ),
    "jarvis_qwen3_voicedesign_4bit": JarvisCandidateProfile(
        candidate_id="jarvis_qwen3_voicedesign_4bit",
        display_name="JARVIS Qwen3-TTS 1.7B VoiceDesign PT-BR (Tier 2 MLX — Aguardando Autorização)",
        engine="mlx_qwen3_tts_voicedesign",
        speaker_id="qwen3_voicedesign:jarvis_ptbr",
        gender="male",
        language="pt-BR",
        tier="tier2_immersive_16gb_pending_download",
        license_name="Apache-2.0 (Qwen/Qwen3-TTS-12Hz-1.7B-VoiceDesign)",
        speed=1.00,
        flow_steps=0,
        silence_scale=0.0,
        inter_clause_pause_ms=80,
        min_ram_gb=16,
        voice_design_prompt=(
            "Voz masculina brasileira natural, barítono refinado, calmo, altamente inteligente, "
            "dicção precisa e ritmo conversacional sereno com sutil cordialidade executiva."
        ),
        description="Arquitetura-alvo mais expressiva com VoiceDesign guiado por descrição natural e suporte oficial ao português (~3.1 GB MLX 8-bit / ~2.1 GB 5-bit; requer download autorizado e espaço em SSD).",
    ),
    "jarvis_chatterbox_multilingual_mlx": JarvisCandidateProfile(
        candidate_id="jarvis_chatterbox_multilingual_mlx",
        display_name="JARVIS Chatterbox Multilingual PT-BR (Tier 2 MLX — Aguardando Autorização)",
        engine="mlx_chatterbox",
        speaker_id="chatterbox:jarvis_ref_ptbr",
        gender="male",
        language="pt-BR",
        tier="tier2_immersive_16gb_pending_download",
        license_name="MIT (resemble-ai/chatterbox)",
        speed=1.00,
        flow_steps=0,
        silence_scale=0.0,
        inter_clause_pause_ms=80,
        min_ram_gb=16,
        voice_design_prompt="Conversacional expressivo com controle de emoção moderada (0.45) via áudio de referência masculino original PT-BR.",
        description="Zero-shot cloning + controle de expressividade emocional em PT-BR sob licença MIT (~1.5–3 GB pesos + PyTorch/MLX; requer download autorizado).",
    ),
}


def list_ptbr_immediate_candidates() -> List[JarvisCandidateProfile]:
    return [
        c
        for c in CANDIDATES.values()
        if c.language == "pt-BR" and c.tier == "tier1_immediate_8gb"
    ]
