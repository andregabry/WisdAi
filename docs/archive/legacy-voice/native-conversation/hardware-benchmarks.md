# Benchmarks Empíricos em Hardware Real (`Apple M2, 8 GB RAM, macOS 27.0.1`)

Todos os números abaixo foram obtidos em execução real neste equipamento e gravados diretamente em [experiments/native-voice/benchmarks/latest_results.json](file:///Users/andregabry/Project/WisdAI/experiments/native-voice/benchmarks/latest_results.json) e nas saídas de execução de `VoiceSmokeTests` / `AgenticVoiceE2ESmoke`. Nenhum dado foi estimado ou extrapolado.

---

## 1. Ambiente Medido

- **CPU / SoC:** `Apple M2` (`8` núcleos: `4` Performance + `4` Efficiency)
- **Memória RAM unificada:** `8.589.934.592` bytes (`8,0 GB`)
- **Disco disponível no momento do benchmark:** `9,99 GiB` livre (`/dev/disk3s3s1` `228 GiB`)
- **SO:** macOS `27.0.1` (`arm64`)

---

## 2. Desempenho Acústico e Computacional dos Candidatos JARVIS (`samples/`)

Cada candidato sintetizou 2 frases reais em português brasileiro (`01_intro` + `02_lateral_brief`, divididas em 2 cláusulas com pausa natural), além da referência inglesa `bm_george`:

| Candidato ID | Motor / Speaker | Amostragem | Duração (`01` / `02`) | `first_audio_ms` (`01` / `02`) | `synth_ms` total (`01` / `02`) | RTF (`01` / `02`) | F0 Mediana (`01` / `02`) | Pico / DC médio |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| `jarvis_baritone_m4` | `supertonic:m4` | `44.100 Hz` | `9,03 s` / `10,86 s` | `598,4 ms` / `1306,5 ms` | `2414,5` / `2843,1` | `0,268` / `0,262` | `121,5` / `127,8 Hz` | `0,357` / `-0,000003` |
| `jarvis_warm_m5` | `supertonic:m5` | `44.100 Hz` | `9,48 s` / `11,49 s` | `587,8 ms` / `1382,1 ms` | `2386,9` / `2924,4` | `0,252` / `0,255` | `90,4` / `89,2 Hz` | `0,420` / `-0,000003` |
| `jarvis_crisp_m1` | `supertonic:m1` | `44.100 Hz` | `9,59 s` / `11,62 s` | `594,5 ms` / `1325,6 ms` | `2396,7` / `2853,0` | `0,250` / `0,245` | `143,2` / `136,3 Hz` | `0,556` / `-0,000002` |
| `jarvis_calm_m3` | `supertonic:m3` (`steps=8`) | `44.100 Hz` | `8,22 s` / `9,83 s` | `478,6 ms` / `1072,3 ms` | `1730,4` / `2138,3` | `0,211` / `0,218` | `96,8` / `96,3 Hz` | `0,406` / `-0,000003` |
| `jarvis_kokoro_alex` | `kokoro:pm_alex` | `24.000 Hz` | `6,87 s` / `7,65 s` | `770,7 ms` / `2071,8 ms` | `4004,8` / `4464,5` | `0,583` / `0,584` | `134,1` / `134,8 Hz` | `0,407` / `+0,000004` |
| `jarvis_en_bm_george` | `kokoro:bm_george` | `24.000 Hz` | `6,90 s` | `933,6 ms` | `4648,4` | `0,675` | `138,7 Hz` | `0,279` / `+0,000004` |

---

## 3. Benchmarks de STT, LLM Metal, Duplex Lateral e Hardware Mac

- **STT Local (`FasterWhisperBackend`, `Systran/faster-whisper-base` CPU `int8`, 4 threads + hotwords):**
  - Load inicial: **`333,13 ms`**
  - Primeira transcrição (fria, WAV 44,1 kHz reamostrado p/ 16 kHz): **`590,15 ms`**
  - Segunda transcrição (quente): **`435,02 ms`**
  - Transcrição obtida: `"Estou auditando os arquivos do projeto Wisd usando Antigravity Codex."`
- **LLM Conversacional Local (`llama-server` Metal `-ngl 99`, `Qwen3-1.7B-Q4_K_M.gguf`):**
  - Boot até `/health = 200`: **`6838,3 ms`**
  - RSS exclusivo `llama-server`: **`1382,9 MB`** (`RSS` processo host Python com modelos TTS/STT carregados antes de encerrar: `1189,4 MB`)
  - Turno 1 (`stream=True`, resumo agêntico): `TTFT = 525,5 ms`, total = **`1885,8 ms`**
  - Turno 2 (`stream=True`, acompanhamento contextual): `TTFT = 185,2 ms`, total = **`954,3 ms`**
- **Execução Duplex, Barge-In Nativo e Consulta Lateral Real (`duplex_and_bargein`):**
  - Reconhecimento não bloqueante ao despachar inspeção (`Turn 3`): **`1132,99 ms`** (incluindo síntese de confirmação em PT-BR).
  - Consulta de status enquanto inspeção ainda rodava em paralelo (`concurrent_status_saw_active_task = True`): completou com estado vivo em paralelo aos `12` ficheiros inspecionados (`1783,4 ms` totais de inspeção lateral).
  - Barge-in real em hardware (`macos_audio_io.swift` / `AVAudioPlayerNode.stop()` interrompendo reprodução em andamento): **`0,96 ms`** (`1,01 ms` na rodada anterior).
  - Barge-in interno no `VoiceSmokeTests` Swift (`Ring/Jitter` + VPIO `VoiceNativeAudioEngine`): **`0,059 ms`**; 32 ciclos consecutivos de startup/teardown VPIO sem erro CoreAudio `-10875`.
  - Memória RSS processo duplex Python (sem LLM interno): **`660,0 MB`**.
- **Suite E2E de Produção Pós-P0 (`AgenticVoiceE2ESmoke`):**
  - Boot daemon OpenJarvis UDS: `boot = 11525 ms`, `rss = 139,7 MB` (pré-Whisper), `470,6 MB` (warm pós-Whisper).
  - Re-recuperação automática pós-`SIGKILL`: PID `89669` -> novo PID `89774` mantendo `12` tools funcionais.
