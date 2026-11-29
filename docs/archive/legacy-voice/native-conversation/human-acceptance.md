# Gate de Aceitação Humana (Fase 4 — Antes da Integração no App Principal)

Conforme definido na Seção 26 e Seção 27 do escopo do projeto, **nenhuma alteração definitiva no fluxo principal do `VoiceOrchestrator` (Fase 5) ou remoção de código legado (Fase 6) foi aplicada**. Este documento consolida os artefatos prontos para sua audição e decisão.

---

## 1. Checklist de Prontidão para Fase 4

- [x] **Fase 1 (P0) corrigida, validada e commitada (`8a310bb`):**
  - Bloqueio total de fallback silencioso masculino → feminino (`Luciana`, `f1`, `pf_dora`).
  - Sincronização simétrica entre seletor da UI e `VoiceIdentityManager` sem reiniciar `AVAudioEngine`.
  - Sliders fantasmas substituídos por parâmetros com efeito real + painel de diagnósticos ao vivo (Seção 19).
  - Todas as suítes Swift (`run-state-smoke.sh`, `run-recovery-smoke.sh`, `run-voice-smoke.sh`, `run-agentic-voice-e2e.sh`) aprovadas (`exit 0`).
- [x] **Fase 2 pesquisada e documentada (`docs/voice/native-conversation/`):**
  - Avaliação real de `NVIDIA PersonaPlex`, `Kyutai Moshi / MLX`, `MiniCPM-o 4.5`, `Qwen-Omni`, `Qwen3-TTS VoiceDesign`, `Chatterbox Multilingual`, `CosyVoice`, `Fish Speech`, `Sesame CSM` e `Dia`.
- [x] **Fase 3 construída e validada em sandbox isolado (`experiments/native-voice/`):**
  - Pipeline duplex não bloqueante (`SemanticTurnManager` + `OpenJarvisLateralBridge` + `JarvisConversationalBrain` + `SherpaCleanTTSProvider` + `FasterWhisper` + `MacOSAudioBridge` nativo CoreAudio/AVFoundation).
  - Contratos explícitos implementados e testados (`5/5 OK`).

---

## 2. Candidatos Masculinos JARVIS PT-BR Disponíveis para Audição (`experiments/native-voice/samples/`)

| Candidato | Arquivo de Introdução (`samples/`) | Arquivo de Briefing Técnico (`samples/`) | Perfil Acústico Real |
| --- | --- | --- | --- |
| **1. JARVIS Barítono Equilibrado (M4 — Recomendado Imediato)** | [jarvis_baritone_m4_01_intro.wav](file:///Users/andregabry/Project/WisdAI/experiments/native-voice/samples/jarvis_baritone_m4_01_intro.wav) | [jarvis_baritone_m4_02_lateral_brief.wav](file:///Users/andregabry/Project/WisdAI/experiments/native-voice/samples/jarvis_baritone_m4_02_lateral_brief.wav) | `44,1 kHz`, `124,7 Hz`, `RTF 0,265` — pronúncia PT-BR mais natural e sem tropeços. |
| **2. JARVIS Executivo Maduro (M5)** | [jarvis_warm_m5_01_intro.wav](file:///Users/andregabry/Project/WisdAI/experiments/native-voice/samples/jarvis_warm_m5_01_intro.wav) | [jarvis_warm_m5_02_lateral_brief.wav](file:///Users/andregabry/Project/WisdAI/experiments/native-voice/samples/jarvis_warm_m5_02_lateral_brief.wav) | `44,1 kHz`, `89,8 Hz`, `RTF 0,253` — timbre grave maduro e encorpado. |
| **3. JARVIS Assistente Ágil (M1)** | [jarvis_crisp_m1_01_intro.wav](file:///Users/andregabry/Project/WisdAI/experiments/native-voice/samples/jarvis_crisp_m1_01_intro.wav) | [jarvis_crisp_m1_02_lateral_brief.wav](file:///Users/andregabry/Project/WisdAI/experiments/native-voice/samples/jarvis_crisp_m1_02_lateral_brief.wav) | `44,1 kHz`, `139,8 Hz`, `RTF 0,247` — timbre masculino mais leve e ágil. |
| **4. JARVIS Alternativo Kokoro (`pm_alex`)** | [jarvis_kokoro_alex_01_intro.wav](file:///Users/andregabry/Project/WisdAI/experiments/native-voice/samples/jarvis_kokoro_alex_01_intro.wav) | [jarvis_kokoro_alex_02_lateral_brief.wav](file:///Users/andregabry/Project/WisdAI/experiments/native-voice/samples/jarvis_kokoro_alex_02_lateral_brief.wav) | `24 kHz`, `134,4 Hz`, `RTF 0,583` — outro motor neural limpo (`Apache-2.0`). |
| **5. JARVIS Mentor Sereno (M3 — com ressalva fonética)** | [jarvis_calm_m3_01_intro.wav](file:///Users/andregabry/Project/WisdAI/experiments/native-voice/samples/jarvis_calm_m3_01_intro.wav) | [jarvis_calm_m3_02_lateral_brief.wav](file:///Users/andregabry/Project/WisdAI/experiments/native-voice/samples/jarvis_calm_m3_02_lateral_brief.wav) | `44,1 kHz`, `96,5 Hz`, `RTF 0,214` — apresentou leve tropeço no encontro vocálico `"estão estáveis"`. |
| **Referência Inglês (`bm_george`)** | [jarvis_en_bm_george_01_ref.wav](file:///Users/andregabry/Project/WisdAI/experiments/native-voice/samples/jarvis_en_bm_george_01_ref.wav) | `—` | `24 kHz`, `138,7 Hz`, `RTF 0,675` — referência britânica em inglês. |

---

## 3. Decisão Solicitada ao Utilizador (Gate Fase 4 -> Fase 5)

1. **Aprovação de candidato vocal + arquitetura duplex:**
   - Qual dos candidatos masculinos PT-BR acima (`M4`, `M5`, `M1` ou `pm_alex`) você aprova como identidade JARVIS padrão para o modo `8 GB Local`?
   - Aprova integrar ao `VoiceOrchestrator` / `OpenJarvisBridge` (Fase 5) a **arquitetura conversacional duplex não bloqueante** validada neste laboratório (captura contínua durante execução de agentes, hold em hesitações, briefing natural por LLM em vez de resumo estático regex do `VoicePresentationEngine`)?
2. **Autorização opcional de download para salto expressivo (`Qwen3-TTS VoiceDesign MLX`):**
   - Atualmente este Mac possui apenas **`10,0 GiB` livre em SSD** e **`8 GB` RAM**.
   - Caso queira comparar **também** uma voz JARVIS sintetizada por **`Qwen3-TTS-12Hz-1.7B-VoiceDesign` via `mlx-audio`** antes da Fase 5, informe se autoriza instalar `mlx-audio` + baixar os pesos (`~2,1–3,1 GB` MLX 5-bit/8-bit). Sem essa autorização explícita, nenhum download será iniciado e seguimos com a integração da arquitetura duplex validada usando os motores limpos já locais.
