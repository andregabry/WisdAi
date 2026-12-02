# WisdAI Desktop

Cliente desktop nativo do **WisdAI** para macOS (`SwiftUI`) e Windows (`Electron`), construído sobre o motor de execução autônoma Codex (`codex-rs` / `app-server` / `codex-code-mode-host`) com suporte multi-provedor, multi-conta, execução simultânea de tarefas, isolamento por projeto, recuperação de turnos e histórico local persistente.

## Estado Atual da Arquitetura (`feature/wisdai-live-rebuild`)

O subsistema de voz legado (implementações V2–V6, WebRTC/Realtime anterior, OpenJarvis e motores locais/remotos associados) foi **integralmente removido** do código ativo nesta branch para preparar uma reconstrução limpa de arquitetura Speech-to-Speech nativa (**WisdAI Live**).

- **Snapshot de backup do código legado:** preservado na branch `backup/legacy-voice-assistant` e em [docs/archive/legacy-voice/](file:///Users/andregabry/Project/WisdAI/docs/archive/legacy-voice/README.md).
- **Relatório completo da remoção:** [docs/voice-rebuild/phase-0-cleanup-report.md](file:///Users/andregabry/Project/WisdAI/docs/voice-rebuild/phase-0-cleanup-report.md).
- **Funcionalidades ativas preservadas (WisdAI Core):**
  - Chat, anexos locais (texto UTF-8, imagens e arquivos de áudio), edição de mensagens e continuidade de sessão.
  - Gestão de projetos com validação estrita de diretórios e inspeção Git (`ProjectContextResolver` e `ExecutionEventBus`).
  - Gestão multi-conta e roteamento automático entre provedores (`Codex` / OpenAI, `Antigravity` CLI / Gemini e `Claude Code` quando instalado).
  - Execução simultânea (até 5 tarefas), aprovações manuais de comandos/arquivos, fila de instruções e recuperação de turnos (`TurnRecoveryCoordinator`).

## Compilação e Testes (`macOS`)

```bash
# Testes de integridade do WisdAI Core
./codex/desktop/macos/tests/run-state-smoke.sh
./codex/desktop/macos/tests/run-recovery-smoke.sh
python3 codex/desktop/macos/tests/thread-lifecycle.py /Applications/WisdAI.app/Contents/MacOS/codex

# Empacotamento .app / .dmg (requer binários arm64 codex e codex-code-mode-host compilados)
./codex/desktop/macos/build-dmg.sh <caminho-codex> <saida.dmg> [caminho-codex-code-mode-host]
```

## Compilação (`Windows`)

Consulte [WINDOWS_BUILD.md](file:///Users/andregabry/Project/WisdAI/WINDOWS_BUILD.md).
