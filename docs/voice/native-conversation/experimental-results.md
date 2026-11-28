# Resultados Experimentais (`experiments/native-voice` — Fase 3)

Registro factual dos experimentos realizados no sandbox isolado [experiments/native-voice/](file:///Users/andregabry/Project/WisdAI/experiments/native-voice/README.md), defeitos descobertos empiricamente durante a validação e comportamento verificado fim-a-fim.

---

## 1. Falhas Reais Descobertas e Corrigidas Durante os Experimentos

1. **Bug de Resample no STT (`WhisperLocalSTTProvider` retornando `""`):**
   - Na primeira execução do benchmark, `FasterWhisper` retornou transcrição vazia (`37,38 ms`) ao receber o buffer WAV de `44,1 kHz` do `Supertonic-3`.
   - **Causa:** `faster_whisper.WhisperModel.transcribe(ndarray)` assume entrada `16.000 Hz`; enviar `44.100 Hz` diretamente deslocou espectros e Silero VAD descartou o áudio.
   - **Correção aplicada em [whisper_stt.py](file:///Users/andregabry/Project/WisdAI/experiments/native-voice/providers/whisper_stt.py):** conversão automática para mono `16.000 Hz`. Resultado pós-fix verificado: `"Estou auditando os arquivos do projeto Wisd usando Antigravity Codex."` (`435,02 ms` warm).
2. **Anomalia G2P em `Supertonic-3` com pseudo-fonética acentuada:**
   - Audição direta (`read_file`) nos WAVs iniciais revelou que substituir `"WisdAI"` por `"Uísd Êi Ai"` induziu `m3` a gaguejar (`"sigo com terrupções"`) e `m5` a pular sílabas.
   - **Correção aplicada em [sherpa_clean_tts.py](file:///Users/andregabry/Project/WisdAI/experiments/native-voice/providers/sherpa_clean_tts.py):** normalização simplificada (`WisdAI -> Wisdai`, divisão automática de `CamelCase`). `jarvis_baritone_m4` e `jarvis_warm_m5` passaram a articular naturalmente; `m3` manteve leve instabilidade em vogais iniciais mesmo a `8` passos (documentado com transparência).
3. **Alucinação do LLM `1.7B` fora de consulta explícita (`Claude Code` inexistente):**
   - No primeiro ensaio de turno livre após inspeção lateral (`Turn 5` com `Qwen3-1.7B`), como `grounding_facts` só era passado em `STATUS_QUERY`, o modelo `1.7B` inventou que `Claude Code` estaria instalado.
   - **Correção aplicada em [duplex_coordinator.py](file:///Users/andregabry/Project/WisdAI/experiments/native-voice/runtime/duplex_coordinator.py) e [openjarvis_bridge.py](file:///Users/andregabry/Project/WisdAI/experiments/native-voice/runtime/openjarvis_bridge.py):** cache real dos CLIs locais (`cached_agents`) e resumo estruturado injetados em todo turno livre contextualizado. No ensaio seguinte com `--use-llm`, todos os turnos (`Turn 1`, `Turn 4`, `Turn 5`, `Proactive Briefing`) responderam **100% fiéis aos factos**: `Gemini Antigravity` e `Codex` disponíveis, `Claude Code (CLI ausente)` indisponível, branch real e símbolos reais (`WisdVoiceOrbPalette`, `VoicePresentationMode`, `VoiceRuntimeLifecycleTag`).
4. **Bloqueio de evento loop assíncrono em resultado lateral + resultado obsoleto síncrono:**
   - `_on_lateral_event` sintetizava síncronamente na thread `asyncio` (corrigido com `asyncio.to_thread`), e `submit()` não limpava `last_final_result` entre execuções (corrigido e coberto por teste de diretório inexistente).

---

## 2. Demonstração Scripted Full-Duplex Verificada com `Qwen3-1.7B Metal` (`--use-llm`)

Execução real via `run_demo.py --mode scripted-duplex --candidate jarvis_baritone_m4 --use-llm`:
- **[Turn 1 | conversation | `first_audio=5191.4ms` | `F0=116.5Hz`]:** `"Boa noite, Jarvis. Tudo operacional por aí?"` → *"Boa noite! O projeto 'macos' está operacional, e os agentes Gemini Antigravity e Codex estão instalados. O Claude Code (CLI ausente) não está disponível."*
- **[Turn 2 | `hold_thinking`]:** `"Então..."` (silêncio curto `650 ms`) → manteve estado `holding_turn` sem interromper o usuário.
- **[Turn 3 | `agent_task` | `lateral_running=True` | `1129.3ms`]:** `"Audita o VoiceOrchestrator..."` → iniciou varredura real assíncrona em segundo plano respondendo imediatamente *"Entendido, já estou verificando em segundo plano."*
- **[Turn 4 | `status_query` concorrente]:** `"Como está o andamento dessa leitura?"` → consultou o progresso real ao vivo sem travar a tarefa: *"O projeto 'macos' está em fase de inspeção de arquivos, com 6 de 12 arquivos verificados. O tempo gasto foi de 1 segundo e 10 milissegundos."*
- **[Turn 5 | `barge_in` (`0.041 ms`)]:** Interrupção durante fala simulada preservou a inspeção lateral e incorporou o ajuste mantendo `Gemini Antigravity` / `Codex` verídicos.
- **[Proactive Briefing]:** Resumo oral natural ao concluir os 12 ficheiros reais do projeto na branch `feature/native-speech-to-speech-jarvis`.

---

## 3. Estado da Suíte Automatizada do Laboratório

Comando: `"/Users/andregabry/Library/Application Support/WisdAI/OpenJarvis/venv/bin/python" -m unittest discover -s experiments/native-voice/tests -p "test_*.py" -v`
- `test_strict_gender_blocks_female_fallback`: `OK`
- `test_semantic_turn_taking_and_normalization`: `OK`
- `test_jarvis_ptbr_acoustic_baseline_and_duplex_lateral`: `OK`
- `test_nextgen_runtime_probes_honest_without_downloads`: `OK`
- `test_whisper_resamples_44k_and_transcribes_ptbr`: `OK`
- **Total:** `5/5` aprovados em `7,525 s`.
