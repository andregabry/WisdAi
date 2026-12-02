# Suporte Real a Idiomas (Foco em Português Brasileiro `pt-BR` e Inglês `en`)

Avaliação empírica e documental de qualidade linguística em **PT-BR** e **EN**, com verificação auditiva direta quando o modelo está instalado neste Mac.

---

## 1. Matriz Comparativa de Idiomas por Motor

| Tecnologia / Modelo | PT-BR (Nativo?) | PT-PT | EN | Evidência verificada |
| --- | --- | --- | --- | --- |
| **Supertonic-3 ONNX** (`M4`, `M5`, `M1`, `M3`) | **Sim (nativo `<pt>`)** | Parcial (sotaque próximo a `pt-BR`) | **Sim (nativo `<en>`)** | **Audição direta confirmada.** `M4` e `M5` com excelente prosódia em PT-BR após normalização de marca (`"Wisdai"`); `M3` apresentou leve gaguejo em transições vocálicas (`estão estáveis`). |
| **Kokoro-82M int8 ONNX** (`pm_alex`, `pm_santa`, `bm_george`, `pf_dora`) | **Sim (`pt-br`)** | **Não** (bloqueado honestamente) | **Sim (`en-us`, `en-gb`)** | **Audição direta confirmada.** `pm_alex` pronuncia PT-BR com clareza e zero gaguejo; `bm_george` entrega sotaque britânico autêntico em EN. |
| **Apple Natural (`AVSpeechSynthesisVoice`) neste Mac** | **Apenas feminino (`Luciana`, `Sandra`)** + Eloquence sintético | Apenas feminino (`Joana`) | Masculino (`Daniel`) | Inspeção ao vivo: nenhuma voz Apple PT-BR masculina natural instalada -> fallback feminino **bloqueado** em `8a310bb`. |
| **Apple `SpeechAnalyzer` / `SpeechTranscriber` (STT)** | **Sim (instalado localmente)** | **Sim (instalado localmente)** | Sim | Probe ao vivo retornou `SPEECH_ANALYZER_LOCALES: ["pt_BR", "pt_PT"]` sem consentimento de rede (`reqNetConsent=false`). |
| **Faster-Whisper `base int8` + Hotwords** | **Sim** | **Sim** | **Sim** | Benchmark real com resample `16 kHz`: transcreveu `"Estou auditando os arquivos do projeto Wisd usando Antigravity Codex."` em **`435 ms`** warm. |
| **Qwen3-TTS (`1.7B-VoiceDesign` / `0.6B`)** | **Sim (oficial entre 10 idiomas)** | Limitado (`pt` genérico / PT-BR predominante) | **Sim** | Documentação oficial `Qwen3-TTS` inclui Português nativo; ainda **não baixado/auditado localmente** aguardando autorização. |
| **Chatterbox Multilingual** | **Sim (oficial entre 20+ idiomas)** | **Sim** | **Sim** | Documentação `resemble-ai/chatterbox` lista Português nativo; ainda **não baixado**. |
| **Kyutai Moshi (`moshiko-mlx-q4`)** | **Não** | **Não** | **Sim (nativo full-duplex)** | Upstream oficial publicado apenas em inglês; descartado como modelo PT-BR. |
| **NVIDIA PersonaPlex 7B** | **Não** | **Não** | **Sim (nativo full-duplex)** | Documentação oficial exclusivamente em inglês. |
| **MiniCPM-o 4.5 Omni-Flow** | **Não em fala duplex** (texto apenas) | Não | **Sim** | Fala full-duplex oficial documentada apenas para EN e ZH. |
| **`jgkawell/jarvis` (Piper VITS)** | **Reprovado** | Reprovado | **Sim (EN-GB)** | Auditoria anterior confirmou fonetização inglesa em frases portuguesas + dependência GPLv3 do `piper-tts`. |

---

## 2. Regras de Ouro de Pronúncia PT-BR Descobertas na Prática

Durante a audição direta dos WAVs na Fase 3, descobrimos duas regras práticas críticas no pipeline neural PT-BR:
1. **Evitar pseudo-fonética com acentos artificiais isolados** (como `"Uísd Êi Ai"`): quebrava o preditor de duração do `Supertonic-3` em `M3`/`M5`, omitindo sílabas. A forma natural simplificada (`"Wisdai"`, `"Wisd Mit"`, divisão automática de `CamelCase` como `VoiceOrchestrator -> Voice Orchestrator`) eliminou pulos em `M4`, `M5` e `pm_alex`.
2. **Alinhar sempre a taxa de amostragem para `16.000 Hz` no STT:** Enviar PCM bruto de `44,1 kHz` para `FasterWhisperBackend` sem reamostragem fez o Silero VAD/STFT descartar a fala e retornar transcrição vazia `""`; com resample linear/sinc para `16 kHz`, a taxa de acerto voltou imediatamente ao normal.
