# Compatibilidade Apple Silicon por Perfil de Hardware (`8 GB` até `64+ GB`)

Mapeamento realista considerando **memória unificada total**, SO (`macOS` consome ~`2,0–2,8 GB`), app desktop `WisdAI.app` + IDE/agentes (`Codex`, `Antigravity`), e limite de disco.

---

## 1. Perfis de Hardware e Alocação Segura

| Perfil Mac | Orçamento Seguro p/ Voz (com App + Agente ativos) | Arquitetura Recomendada | Motores Compatíveis |
| --- | --- | --- | --- |
| **`8 GB` RAM (Equipamento atual: Apple M2)** | **`<= 2,2–2,5 GB` RSS total de voz** | **Modular Streaming Full-Duplex** (`Whisper/SpeechAnalyzer + Qwen3-1.7B Metal + Supertonic-3 C-API`) | `SpeechAnalyzer` (`~0` RSS externo) ou `FasterWhisper base int8` (~`330–470 MB`), `Qwen3-1.7B-Q4_K_M` (`1,38 GB` medido), `Supertonic-3` / `Kokoro-82M` (`sherpa-onnx` ~`130–350 MB`). **Inviáveis aqui:** `Moshi MLX 7B`, `PersonaPlex 7B`, `MiniCPM-o 4.5`, `Qwen3-Omni 30B`. |
| **`16 GB` RAM** | **`<= 5,5–6,5 GB` RSS voz** | **Duplex Expressivo** (`Whisper + Qwen3-1.7B/4B + Qwen3-TTS-1.7B-VoiceDesign MLX 5-bit/8-bit` ou `Chatterbox MLX`; `Moshi MLX q4` apenas em EN isolado) | Todos do perfil `8 GB` + **`Qwen3-TTS-12Hz-1.7B-VoiceDesign` (`MLX 4/5/8-bit`)**, **`Chatterbox Multilingual MLX`**, `Qwen3-4B-Instruct Q4_K_M`, **`Moshi MLX q4` (apenas modo EN experimental sem carga pesada simultânea)**. |
| **`24 GB` RAM** | **`<= 10–12 GB` RSS voz** | **Duplex Expressivo Multi-Modelo Confortável** | Roda confortavelmente `Whisper small/medium` + LLM conversacional `Qwen3-4B/8B` + `Qwen3-TTS-1.7B-VoiceDesign BF16/8-bit` em paralelo com múltiplos agentes sem swap. |
| **`32 GB` RAM** | **`<= 16 GB` RSS voz** | **Duplex Expressivo Avançado + Experimentos Omni S2S** | Permite testar modelos `8B–14B` (`MiniCPM-o`, `Ultravox 8B + TTS`, `Moshi BF16 EN`) mantendo Xcode/IDE e agentes abertos. |
| **`64 GB+` RAM** | **`<= 32+ GB` RSS voz** | **S2S Omni Completo Multi-Stream Local** | Suporta checkpoints `Qwen3-Omni-30B-A3B` 4-bit MLX, `GLM-4-Voice` / `Step-Audio` pesados e pipelines multi-agente simultâneos localmente. |

---

## 2. Estado Real Desta Máquina (`Apple M2 8 GB`)

- Memória física: `8.589.934.592` bytes (`8,0 GB`), 8 núcleos (`4` P-cores + `4` E-cores).
- Espaço livre em disco medido: **`9,99–10,0 GiB` livre** em `/dev/disk3s3s1` (`228 GiB` total).
- Ativos já cacheados em `~/Library/Application Support/WisdAI/`: `1,45 GB` em `Voice/` + `257 MB` em `OpenJarvis/venv` + `451 MB` em `~/.cache/huggingface/hub/models--Systran--faster-whisper-base`.
- **Implicação prática:** Baixar `Moshi MLX q4` (`~5,2 GB`) ou `PersonaPlex 7B` consumiria > `50%` do SSD livre restante e ainda excederia a RAM segura sob carga multi-agente. Já um teste autorizado de `Qwen3-TTS-12Hz-1.7B-VoiceDesign` (`4/5-bit MLX` ~`2,1 GB` + `mlx-audio`) cabe em disco, mas requer autorização explícita do utilizador antes de qualquer download.
