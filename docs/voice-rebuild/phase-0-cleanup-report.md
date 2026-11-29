# WisdAI — Relatório de Remoção do Assistente de Voz Legado e Preparação para o WisdAI Live (Fase 0)

> **Data:** 2026-11-29  
> **Branch ativa:** `feature/wisdai-live-rebuild`  
> **Branch de backup preservada:** `backup/legacy-voice-assistant` (`origin/backup/legacy-voice-assistant`, commit [`c21303c`](https://github.com/andregabry/WisdAi/commit/c21303c))  
> **Branch principal (`main`):** `d2129bb` (intocada)  
> **Escopo:** Exclusivamente limpeza integral da arquitetura de voz legada (V2–V6, OpenJarvis, motores TTS/STT locais e fallback remoto legado), preservação do **WisdAI Core** e preparação de linha de base limpa para futura reconstrução nativa (**WisdAI Live**). Nenhuma funcionalidade nova de voz foi implementada nem modelos novos foram baixados nesta fase.

---

## 1. Preservação, Segurança e Ponto de Recuperação (Git)

Antes de qualquer exclusão no código ativo, todo o estado anterior foi preservado integralmente sem reescrita de histórico nem `force push`:

- **Branch e commit auditados inicialmente:** `feature/native-speech-to-speech-jarvis` no commit `c21303c`.
- **Snapshot completo de backup publicado no GitHub:** branch `backup/legacy-voice-assistant` criada em `c21303c` e enviada via push para `origin/backup/legacy-voice-assistant` (`03d6a3b..c21303c`).
- **Branch de reconstrução limpa:** `feature/wisdai-live-rebuild` ramificada a partir de `c21303c`.
- **Série de commits organizados na branch `feature/wisdai-live-rebuild`:**
  1. `622fee4` — `chore(runtime): remove legacy voice engines, OpenJarvis runtime and PoC lab` (`997 files changed, 198560 deletions(-)`) + remoção em disco dos 4 arquivos `.py` residuais sob `OpenJarvisRuntime/src/openjarvis/learning/optimize/personal/` (previamente ignorados por `codex/.gitignore`).
  2. `989e9f2` — `chore(voice): remove legacy voice assistant modules` (`15 files changed, 50 insertions(+), 23772 deletions(-)`).
  3. `c37da62` — `refactor(ui): remove legacy voice interface` (`4 files changed, 28 insertions(+), 1669 deletions(-)`).
  4. `28b8235` — `chore(config): clean obsolete voice settings and packaging` (`3 files changed, 1 insertion(+), 43 deletions(-)`).
  5. `e91afe5` — `test(core): validate application after voice removal` (`6 files changed, 25 insertions(+), 2527 deletions(-)`).
  6. Commit final de documentação (`docs(voice): archive legacy docs, update README and add phase-0 cleanup report`): arquivamento dos 65 documentos legados em `docs/archive/legacy-voice/`, `README.md` na raiz e este relatório.

---

## 2. O Que Foi Removido do Código Ativo

### 2.1. Módulos Swift de Voz Legados (`codex/desktop/macos/`) — 13 arquivos removidos
- `DesktopCodexVoiceWebRTC.swift` (`-1.373` linhas)
- `DesktopVoice.swift` (`-2.247` linhas)
- `OpenJarvisBridge.swift` (`-1.218` linhas)
- `OpenJarvisWorkspaceAdapter.swift` (`-502` linhas)
- `VoiceConversationEngine.swift` (`-1.257` linhas)
- `VoiceGateway.swift` (`-1.834` linhas)
- `VoiceHUDViews.swift` (`-1.104` linhas)
- `VoiceIdentityProfile.swift` (`-2.603` linhas)
- `VoiceMemoryAndTelemetry.swift` (`-1.261` linhas)
- `VoiceNativeAudioEngine.swift` (`-2.461` linhas)
- `VoiceNeuralRuntime.swift` (`-2.366` linhas)
- `VoiceOrchestrator.swift` (`-3.485` linhas)
- `VoiceSpeechUnderstanding.swift` (`-532` linhas)

### 2.2. Runtimes Python, PoCs e Empacotamento Legados
- **`codex/desktop/macos/OpenJarvisRuntime/`**: diretório integralmente removido (699 arquivos `.py` rastreados / `182.877` linhas + scripts de ponte `wisdai_bridge/` + 4 arquivos `.py` locais ignorados).
- **`experiments/native-voice/`**: laboratório experimental de voz removido integralmente (`30` arquivos entre scripts Python, adaptador MLX/Sherpa/Whisper, amostras `.wav` e testes PoC).
- **Empacotamento e Manifesto macOS:**
  - `codex/desktop/macos/build-dmg.sh`: removidas as referências aos 13 arquivos `.swift` excluídos e o empacotamento de `OpenJarvisRuntime`, `bin/uv` e `LICENSE-OPENJARVIS.txt`.
  - `codex/desktop/macos/Info.plist`: removidas as chaves legadas `NSMicrophoneUsageDescription` e `NSSpeechRecognitionUsageDescription` (permaneceram apenas metadados do app desktop `local.wisdai.desktop`, versão `0.7.1`).
  - `codex/NOTICE`: restaurado apenas para atribuição do núcleo OpenAI Codex e Ratatui (removida a seção de OpenJarvis, Sherpa-ONNX, Supertonic, Kokoro e Whisper).

### 2.3. Interface, Fluxos de Voz e Preferências Obsoletas
- **`codex/desktop/macos/WisdCode.swift` e `UnifiedAgenticPipeline.swift`:**
  - Removido `import AVFoundation`, `VoiceController`, propriedades `speakReplies`, `recorder`/`recording`/`speaker`/`toggleRecording`, handlers `thread/realtime/*` e tipos exclusivos de voz (`VoiceActionRiskTier`, `VoiceSpecialistAgentHint`, `VoiceTaskSummarySnapshot`, `VoiceDelegationDispatchResult`, `ContextualTranscriptNormalizer`, `VoicePresentationEngine`, `.voice` / `.voiceIntervention`).
  - Adicionado `Workspace.cleanupObsoleteLegacyVoiceDefaults()` executado na inicialização de `WisdAIApp` para purgar automaticamente chaves legadas de preferências de voz (`voice.*`, seletores e flags antigos) em `UserDefaults`, preservando intactas contas, projetos, threads e preferências gerais.
- **`codex/desktop/macos/DesktopShell.swift`:** removidos botão e menu de voz no compositor, botão de ditado, `FloatingVoiceOrbOverlayView`, `InlineDictationBarView`, `InlineVoiceBarView`, `voiceDialog`, banners de erro de voz/ditado e controles de leitura em voz alta nas respostas (mantendo `AnimatedThinkingOrb` no modo texto e botão Copiar).
- **`codex/desktop/macos/DesktopSettings.swift` e `DesktopPanels.swift`:** removida a aba `"Voz"`, `VoiceSettingsSection`, `VoiceGenderCard`, `VoiceSelectorPopoverView`, `openMacOSSpeechSettings` e o cartão legado de voz nos painéis.
- **`codex/desktop/windows/src/renderer/index.html`:** removido `<button class="composer-btn voice-btn" id="voiceBtn" title="Modo de Voz">`.

### 2.4. Testes Legados de Voz e Documentação Obsoleta
- **Suítes de teste legadas removidas (`codex/desktop/macos/tests/`):** `AgenticVoiceE2ESmoke.swift` (`-931`), `VoicePoC.swift` (`-169`), `VoiceSmokeTests.swift` (`-1.237`), `run-agentic-voice-e2e.sh` (`-64`) e `run-voice-smoke.sh` (`-21`).
- **`docs/voice/` -> `docs/archive/legacy-voice/`:** todos os `65` documentos legados foram arquivados fora da documentação ativa com um [`README.md`](file:///Users/andregabry/Project/WisdAI/docs/archive/legacy-voice/README.md) explícito de obsolescência.

---

## 3. O Que Foi Integralmente Preservado (WisdAI Core & Assets Futuros)

### 3.1. Núcleo Desktop e Motor Codex (`100%` operacional)
- **`codex/codex-rs/`**: preservado integralmente. Buscas em `codex/codex-rs` confirmaram `0` referências a `OpenJarvis`, `Supertonic`, `Kokoro`, `Sherpa`, `FasterWhisper`, `Ultron` ou `JARVIS`. Os diretórios upstream `codex/codex-rs/voice-host` e `codex/third_party/voice` são módulos do upstream Codex Core não vinculados pelos binários nem pela UI do WisdAI.
- **Módulos macOS essenciais mantidos (`11` arquivos Swift):** `WisdCode.swift`, `UnifiedAgenticPipeline.swift`, `DesktopShell.swift`, `DesktopSettings.swift`, `DesktopPanels.swift`, `DesktopModels.swift`, `DesktopRecovery.swift`, `DesktopAccounts.swift`, `DesktopInspector.swift`, `DesktopModals.swift`, `DesktopSpace.swift` — garantindo:
  - Chat completo, edição de mensagens, continuidade de sessões e anexos locais (`attach(_ url:)` para texto UTF-8, imagens e áudio).
  - Gestão de projetos, isolamento por diretório e inspeção Git (`ProjectContextResolver` e `ExecutionEventBus`).
  - Execução simultânea (até 5 tarefas), aprovações manuais de comandos/arquivos e recuperação de turnos (`TurnRecoveryCoordinator`, `RecoverySmoke.swift`, `RecoveryLive.swift`).
  - Gestão multi-conta e roteamento automático entre provedores (`Codex`, `Antigravity` CLI, `Claude Code`), histórico e banco SQLite local (`ChatStorage`).

### 3.2. Ativos Vocais para a Próxima Fase (`voice-profiles/jarvis/`)
Preservados **integralmente sem modificação, conversão, clonagem ou treinamento**, prontos para uso futuro no **WisdAI Live**:

| Diretório | Arquivos | Tamanho Total | Modificação |
| :--- | :--- | :--- | :--- |
| `voice-profiles/jarvis/` | `11` arquivos `.mp3` (`10` clipes individuais entre `475 KB` e `531 KB` + `1` arquivo de `4,8 MB`, gerados em `2026-11-28 18:23–18:58`) | `~10 MB` (`19.912` blocos de 512 B listados) | **Nenhuma (intactos)** |

### 3.3. Dados Locais do Utilizador e Armazenamento de Core (Preservados)
- `~/Library/Application Support/WisdAI/Database`: `1,1 MB`
- `~/Library/Application Support/WisdAI/Chats`: `12 KB`
- `~/Library/Application Support/WisdAI/Recovery`: `12 KB`
- `~/Library/Application Support/WisdAI/Projects`: `0 B`
- `UserDefaults` (`local.wisdai.desktop`): **`18` chaves ativas preservadas** (`wisdcode.desktop.aiAccountsList`, `wisdcode.desktop.projects`, `wisdcode.desktop.projectsList`, `wisdcode.desktop.lastSelectedThread`, `wisdcode.desktop.pinnedProjects`, `wisdcode.desktop.pinnedThreads`, `wisdcode.desktop.recentCollapsed`, `wisdcode.effort`, `wisdcode.inspectorWidth`, `wisdcode.mode`, `wisdcode.model`, `wisdcode.sidebarWidth`, além de estados de janela/painéis do AppKit/SwiftUI) e **`0` chaves residuais de voz**.

---

## 4. Comparativo Direto: Antes × Depois

Todas as métricas abaixo foram medidas diretamente neste ambiente (`MacBook Pro Mac14,7`, Apple M2, `8 GB` RAM, `macOS 27.0.1` Build `26A434`):

| Indicador | Antes (Legacy V6 / OpenJarvis) | Depois (`feature/wisdai-live-rebuild`) | Variação |
| :--- | :--- | :--- | :--- |
| Arquivos Swift no app (`codex/desktop/macos/*.swift`) | `24` arquivos (`40.539` LOC) | `11` arquivos (`15.179` LOC) | `-13` arquivos (`-25.360` LOC / `-62,55%`) |
| Arquivos Swift de teste (`codex/desktop/macos/tests/*.swift`) | `6` arquivos (`3.028` LOC) + `2` runners de voz | `3` arquivos (`611` LOC) | `-3` arquivos Swift, `-2` scripts (`-2.417` LOC) |
| Runtime Python (`OpenJarvisRuntime/**/*.py`) | `699` arquivos (`182.877` LOC) | `0` arquivos | `-100%` removido |
| Laboratório experimental (`experiments/native-voice/`) | `30` arquivos | `0` arquivos | `-100%` removido |
| Docs de voz ativos (`docs/voice/`) vs. arquivados | `65` ativos em `docs/voice/` | `0` ativos (`66` em `docs/archive/legacy-voice/`) | `100%` arquivados |
| Tamanho de `/Applications/WisdAI.app` | `704.480 KB` (`~688,0 MiB`) | `660.384 KB` (`~644,9 MiB`) | `-44.096 KB` (`~43,1 MiB` menor) |
| Recursos no bundle (`Contents/Resources/`) | Incluía runtime/licença OpenJarvis/assets de voz | Apenas `AppIcon.icns`, `BrandLogo.png`, `LICENSE`, `NOTICE` (`~1,7 MB`) | Limpo |
| Frameworks de áudio/voz linkados em `WisdAI` (`otool -L`) | Ligado a `AVFoundation` / subsistemas de áudio | **0** dependências `AVFoundation` / `AVFAudio` / `Speech` / `sherpa` | Desacoplado |
| Processos auxiliares de voz em execução (`ps`) | `WisdAI` + `codex` + `2` processos `OpenJarvis/venv/bin/python` | `WisdAI` + `codex` (filho único) | `-2` processos Python/OpenJarvis em background |
| RSS em repouso observado (`WisdAI` + `codex`) | `46.208 KB` (`WisdAI` V6) + `93.968 KB` (`codex`) + `14.400 KB` (2× Python OpenJarvis) | Estável em repouso: `35.136 KB` (`WisdAI`) + `57.664 KB` (`codex`); pós cold-launch (`2,5 s`): `153.504 KB` (`WisdAI`) + `117.440 KB` (`codex`) | Zero processos Python/Llama/Sherpa/Whisper; `124,2 ms` até criação do PID via `open -g` |
| Tempo de compilação limpa macOS (`build-dmg.sh`) | N/D | `70 s` (compilação Swift `arm64`, `codesign --strict` + `.dmg` `197.016 KB`) | Compilação limpa sem erros ou warnings Swift |
| Chaves de voz em `UserDefaults` (`local.wisdai.desktop`) | Chaves `voice.*` legadas presentes | `0` chaves de voz; `18` chaves Core intactas | Migração automática na inicialização |

---

## 5. Validações Executadas Pós-Limpeza

Todas as verificações abaixo foram executadas após o último commit de código/testes (`e91afe5`):

| Verificação | Comando / Escopo | Resultado Observado |
| :--- | :--- | :--- |
| Núcleo de estado, contas, SQLite e limpeza de defaults | `./codex/desktop/macos/tests/run-state-smoke.sh` (`StateSmoke.swift`) | **PASS** (saída `0`; todos os casos aprovados, incluindo migração de `UserDefaults` legados, `ProjectContextResolver` e `ExecutionEventBus`) |
| Recuperação, concorrência e isolamento | `./codex/desktop/macos/tests/run-recovery-smoke.sh` (`RecoverySmoke.swift`) | **PASS** (saída `0`; fallback, limites estritos, duplicidade, restart e privacidade efêmera aprovados) |
| Ciclo de vida de threads no `codex app-server` | `python3 codex/desktop/macos/tests/thread-lifecycle.py /Applications/WisdAI.app/Contents/MacOS/codex` | **PASS** (saída `0`; criação, leitura, renomeação, arquivo/desarquivo e remoção verificados) |
| Compilação limpa macOS e assinatura | `./codex/desktop/macos/build-dmg.sh ... /tmp/WisdAI-Clean-Rebuild.dmg ...` + `codesign --verify --deep --strict /Applications/WisdAI.app` + `hdiutil verify` | **PASS** (`70 s`; zero erros/warnings de `swiftc`; assinatura `--strict` OK; imagem DMG válida com `197.016 KB`) |
| Verificação sintática JS do cliente Windows | `node --check` em `codex/desktop/windows/src/main/{index,preload}.js` e `src/renderer/app.js` | **OK** nos 3 arquivos verificados; ver nota abaixo sobre `engine.js` |
| Teste ao vivo de turno com LLM externo (`run-recovery-live.sh`) | `codex/desktop/macos/tests/run-recovery-live.sh` | **Não executado** nesta fase (requer chamada externa em tempo real) |

> **Observação sobre o cliente Windows (`codex/desktop/windows/src/main/engine.js`):**  
> Ao validar individualmente os arquivos JS do cliente Windows com `node --check`, `engine.js` falhou na linha `60` (`], null, 2));` fechando `{` aberto na linha `52`). A comparação contra `backup/legacy-voice-assistant` confirmou que essa falha é **pré-existente** desde o commit inicial `d2129bb` e não teve relação com a remoção do `#voiceBtn` em `index.html`; ela foi preservada sem alterações para manter o escopo estrito da Fase 0.

---

## 6. Diretórios Locais de Modelos e Runtimes Legados (Limpeza Local Autorizada)

Conforme autorização explícita do utilizador em `2026-11-29`, os diretórios e caches legados abaixo foram **removidos do disco local** sem afetar `Database` (`1,5 MB`), `Chats` (`12 KB`), `Recovery` (`12 KB`), `Projects` (`0 B`) nem `voice-profiles/jarvis/`:

| Diretório Local | Conteúdo Identificado | Tamanho Medido | Estado Atual |
| :--- | :--- | :--- | :--- |
| `~/Library/Application Support/WisdAI/Voice` | `kokoro-82m-ptbr-onnx`, `supertonic-3-multilang-int8`, `qwen3-1.7b-q4_k_m`, `llama-cpp-b12809-metal`, `sherpa-onnx-v1.13.8-arm64` | `1,5 GB` | **Removido** (`rm -rf`) |
| `~/Library/Application Support/WisdAI/OpenJarvis` | Ambiente `venv`, `bin/uv`, `memory`, `logs`, `run` | `336 MB` | **Removido** (`rm -rf`) |
| `~/.cache/huggingface/hub/models--Systran--faster-whisper-base` | Referência + blob compartilhado (`blobs/0c/0c4d8d81...`, `~145 MB` reais) e `.locks` de `Systran/faster-whisper-base` | `282 MB` (`~145 MB` blob) | **Removido** (`rm -rf`) |
| `~/.cache/huggingface/hub/` (blob residual órfão) | Blob compartilhado (`blobs/0c/0c0ac263...`, `312 MB`) + `.locks/models--hexgrad--Kokoro-82M` sem pasta `models--hexgrad--Kokoro-82M` ativa | `312 MB` | Preservado até autorização adicional |

> **Nota adicional sobre artefatos locais ignorados:** o diretório `dist/` na raiz (com `WisdAI-V6.dmg` e `WisdAI.app` de 2026-11-27) e `codex/desktop/windows/dist/` estão listados no `.gitignore`, não integram o código versionado e contêm apenas builds locais anteriores; `/Applications/WisdAI.app` já foi atualizado com o build limpo desta fase.

---

## 7. Como Restaurar a Versão Anterior (Rollback)

Caso seja necessário consultar ou restaurar integralmente o assistente de voz legado a qualquer momento:

```bash
# 1. Alternar apenas para inspeção ou restauração em nova branch local:
git fetch origin backup/legacy-voice-assistant
git checkout -b restore/legacy-voice origin/backup/legacy-voice-assistant

# 2. Ou restaurar pontualmente um arquivo específico para o diretório de trabalho:
git checkout backup/legacy-voice-assistant -- <caminho/do/arquivo>
```

Nenhum histórico foi reescrito (`main` permanece em `d2129bb` e `backup/legacy-voice-assistant` permanece em `c21303c`). O repositório encontra-se em estado limpo, estável e pronto para a próxima fase de arquitetura nativa (**WisdAI Live**).
