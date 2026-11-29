# Design da Identidade Vocal Masculina JARVIS (`pt-BR`)

Este documento descreve os princípios acústicos e os candidatos masculinos originais criados e auditados em [experiments/native-voice/providers/jarvis_candidates.py](file:///Users/andregabry/Project/WisdAI/experiments/native-voice/providers/jarvis_candidates.py), com geração limpa (zero DSP metálico ou pitch-shift artificial).

---

## 1. Diretrizes de Design Vocal

1. **Identidade masculina original inspirada no arquétipo JARVIS:**
   - Timbre masculino estável (**F0 fundamental entre `89 Hz` e `143 Hz`**), dicção nítida, ritmo sereno, cordialidade executiva e ausência total de timbre robótico ou ecos metálicos sintéticos.
   - Sem clonagem não autorizada de vozes humanas reais nem distribuição de checkpoints de terceiros sem procedência clara (motivo pelo qual `jgkawell/jarvis` permanece rejeitado).
2. **Qualidade em Português Brasileiro nativo:**
   - Uso de `normalize_for_natural_speech` dividindo siglas e identificadores (`VoiceOrchestrator -> Voice Orchestrator`, `WisdAI -> Wisdai`, `WisdMeet -> Wisd Mit`), preservando pausas naturais de respiração entre cláusulas (`105–120 ms` de silêncio limpo em pontuação).
3. **Bloqueio rígido contra voz feminina:**
   - Todos os candidatos carregam validação estrita de gênero (`VoiceResolutionTruth.assert_strict_gender()` e `SherpaCleanTTSProvider.resolve_voice_strict`).

---

## 2. Candidatos Auditados para Aprovação Humana (Tier 1 Imediato — Apple M2 8 GB)

Todos os candidatos abaixo foram sintetizados em `experiments/native-voice/samples/` e inspecionados diretamente via leitura de áudio:

| Candidato ID | Motor / Speaker | SR | F0 Médio Medido | RTF Médio | Passos / Speed | Avaliação Auditiva Direta (`read_file`) |
| --- | --- | --- | --- | --- | --- | --- |
| **`jarvis_baritone_m4`** *(Recomendado Principal)* | `Supertonic-3` (`supertonic:m4`, `MIT`) | `44,1 kHz` | **`124,7 Hz`** | `0,265` | `10` / `1.00` | **Mais equilibrado e articulado em PT-BR.** Entoação fluida, zero pulos em `01_intro` e `02_lateral_brief`, presença masculina clara e natural. |
| **`jarvis_warm_m5`** | `Supertonic-3` (`supertonic:m5`, `MIT`) | `44,1 kHz` | **`89,8 Hz`** | `0,253` | `10` / `1.01` | Barítono grave e encorpado, excelente presença executiva em explicações técnicas (`02_lateral_brief` limpo); transição em vogal aberta ocasionalmente levemente fechada (`estáveis`). |
| **`jarvis_crisp_m1`** | `Supertonic-3` (`supertonic:m1`, `MIT`) | `44,1 kHz` | **`139,8 Hz`** | `0,247` | `10` / `1.00` | Voz masculina mais leve e rápida (~`140 Hz`), clara e responsiva para interações ágeis; menor gravidade vocal que `m4`/`m5`. |
| **`jarvis_kokoro_alex`** | `Kokoro-82M int8` (`pm_alex`, `Apache-2.0`) | `24 kHz` | **`134,4 Hz`** | `0,583` | `—` / `1.02` | Excelente estabilidade fonética alternativa em motor distinto (zero gaguejo nas duas amostras), porém `24 kHz` e ~`2,2×` mais lento que Supertonic-3 em CPU. |
| **`jarvis_calm_m3`** *(Caveat observado)* | `Supertonic-3` (`supertonic:m3`, `MIT`) | `44,1 kHz` | **`96,5 Hz`** | `0,214` | `8` / `0.98` | Apesar da boa gravidade vocal (`~96 Hz`), apresentou pequeno tropeço fonético no início vocálico de `estão estáveis` tanto em `12` quanto em `8` passos. Documentado honestamente para decisão humana. |
| **`jarvis_en_bm_george`** *(Ref. EN)* | `Kokoro-82M int8` (`bm_george`) | `24 kHz` | **`138,7 Hz`** | `0,675` | `—` / `1.00` | Referência britânica masculina autêntica em inglês para comparação de personalidade (não aplicável em PT-BR). |

---

## 3. Candidatos Tier 2 (Salto Expressivo — Mediante Autorização de Download e Hardware `>= 16 GB` Rec.)

Caso o utilizador autorize futuramente download de pesos `MLX` expressivos:
1. **`jarvis_qwen3_voicedesign_4bit` (`Qwen/Qwen3-TTS-12Hz-1.7B-VoiceDesign`, `Apache-2.0`):**
   - Prompt desenhado em [jarvis_candidates.py](file:///Users/andregabry/Project/WisdAI/experiments/native-voice/providers/jarvis_candidates.py): *"Voz masculina brasileira natural, barítono refinado, calmo, altamente inteligente, dicção precisa e ritmo conversacional sereno com sutil cordialidade executiva."*
   - Benefício esperado: prosódia contextual e emoção muito superiores a TTS ONNX padrão em PT-BR. Custo: ~`2,1–3,1 GB` de SSD + ~`6–8+ GB` RAM unificada em conjunto com LLM.
2. **`jarvis_chatterbox_multilingual_mlx` (`resemble-ai/chatterbox`, `MIT`):**
   - Controle de expressividade contínua em `pt-BR`/`pt-PT` via áudio semente sintético original sem clonagem de terceiros.
