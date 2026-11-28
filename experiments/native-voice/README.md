# WisdAI Native Speech-to-Speech & JARVIS Conversation Lab (`experiments/native-voice`)

Sandbox experimental isolado do código principal (`VoiceOrchestrator`), destinado à pesquisa reproduzível, arquitetura full-duplex orientada a eventos, comparação acústica de identidades masculinas JARVIS em PT-BR e integração lateral não bloqueante com o núcleo agêntico do OpenJarvis.

## Estrutura

```text
experiments/native-voice/
├── README.md
├── run_demo.py                     # Demo executável interativa (mic macOS / cli / replay-wav / scripted-duplex)
├── providers/
│   ├── base.py                     # Contratos estritos (Requested/Configured/Loaded/Effective + anti-fallback feminino)
│   ├── jarvis_candidates.py        # Perfis masculinos JARVIS PT-BR (Tier 1 imediato + Tier 2 MLX planejado)
│   ├── sherpa_clean_tts.py         # Runtime C-API Sherpa-ONNX limpo (Supertonic-3 44.1kHz MIT + Kokoro 24kHz Apache-2.0)
│   ├── whisper_stt.py              # STT local Faster-Whisper int8 com hotwords dinâmicos WisdAI
│   └── mlx_audio_adapter.py        # Adaptador honesto para Qwen3-TTS VoiceDesign / Chatterbox / Moshi MLX (requer autorização de download)
├── runtime/
│   ├── contracts.py                # Mensagens estruturadas ConversationalIntent / ToolRequest / ToolProgress / PartialResult / FinalResult / ExecutionError / Cancellation
│   ├── turn_manager.py             # VAD semântico, hesitações, hold-to-think, backchanneling e barge-in
│   ├── openjarvis_bridge.py        # Orquestração lateral assíncrona real com projetos locais e callback UDS WisdAI
│   ├── jarvis_brain.py             # Núcleo conversacional JARVIS sobre llama-server Metal (Qwen3-1.7B) sem leitura literal de relatórios
│   ├── macos_audio_io.swift        # Ponte nativa macOS AVAudioEngine (captura 16kHz + playback + flush imediato no barge-in)
│   ├── audio_bridge.py             # Compilador/controlador Python da ponte macos_audio_io
│   └── duplex_coordinator.py       # Coordenador full-duplex não bloqueante ponta a ponta
├── benchmarks/
│   ├── run_benchmarks.py           # Benchmark real de latência, F0, RTF, barge-in e RSS/CPU em Apple Silicon
│   └── latest_results.json         # Métricas medidas na máquina atual (gerado por run_benchmarks.py)
├── samples/                        # Áudios WAV reais gerados para audição humana comparativa dos candidatos JARVIS
└── tests/
    └── test_native_voice_lab.py    # Suíte automatizada de contratos, turn-taking, anti-fallback e consultas laterais
```

## Requisitos do Ambiente

- Ambiente Python já gerenciado pelo WisdAI:
  - `~/Library/Application Support/WisdAI/OpenJarvis/venv/bin/python`
- Ativos já presentes em disco (`~1,45 GB` no total; nenhum download grande é disparado automaticamente):
  - `llama-server` (`llama-cpp-b12809-metal`) + `Qwen3-1.7B-Q4_K_M.gguf`
  - `libsherpa-onnx-c-api.dylib` (`sherpa-onnx v1.13.8`)
  - `supertonic-3-multilang-int8` (`44.1 kHz`, speakers `m1..m5` e `f1..f5`)
  - `kokoro-82m-ptbr-onnx` (`24 kHz`, speakers `pm_alex`, `pm_santa`, `bm_george`, `pf_dora`, etc.)
  - `Systran/faster-whisper-base` (`int8`)

## Como Executar

### 1. Suíte automatizada do laboratório
```bash
"/Users/andregabry/Library/Application Support/WisdAI/OpenJarvis/venv/bin/python" -m unittest discover -s experiments/native-voice/tests -p "test_*.py" -v
```

### 2. Gerar candidatos JARVIS PT-BR e rodar benchmarks reais
```bash
"/Users/andregabry/Library/Application Support/WisdAI/OpenJarvis/venv/bin/python" experiments/native-voice/benchmarks/run_benchmarks.py --candidate-samples
```

### 3. Demo conversacional duplex (cenário interativo completo com consulta lateral real e barge-in)
```bash
"/Users/andregabry/Library/Application Support/WisdAI/OpenJarvis/venv/bin/python" experiments/native-voice/run_demo.py --mode scripted-duplex --candidate jarvis_baritone_m4 --play
```

### 4. Demo interativa via microfone real macOS (`AVAudioEngine` + `Whisper`)
```bash
"/Users/andregabry/Library/Application Support/WisdAI/OpenJarvis/venv/bin/python" experiments/native-voice/run_demo.py --mode mic --candidate jarvis_baritone_m4
```

### 5. Demo interativa via terminal (digitando turnos enquanto tools OpenJarvis executam em paralelo)
```bash
"/Users/andregabry/Library/Application Support/WisdAI/OpenJarvis/venv/bin/python" experiments/native-voice/run_demo.py --mode cli --candidate jarvis_baritone_m4 --play
```
