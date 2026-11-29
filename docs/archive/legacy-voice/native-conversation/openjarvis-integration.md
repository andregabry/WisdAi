# Integração Conversacional Lateral com OpenJarvis (`experiments/native-voice`)

A principal causa de artificialidade e travamento conversacional identificada no sistema anterior era acoplar o ciclo de captura de fala diretamente à execução agêntica (`VoiceOrchestrator.swift:1597,2176` bloqueando STT durante `.processing`/`.consultingAgent`) e despejar relatórios markdown pelo `VoicePresentationEngine.composeSpokenSummary`.

A arquitetura experimental validada em [experiments/native-voice/runtime/](file:///Users/andregabry/Project/WisdAI/experiments/native-voice/runtime/contracts.py) desacopla integralmente os dois mundos.

---

## 1. Contratos Explícitos Entre Camadas ([contracts.py](file:///Users/andregabry/Project/WisdAI/experiments/native-voice/runtime/contracts.py))

```text
Usuário (voz contínua)
  │
  ▼
SemanticTurnManager ──▶ ConversationalIntent
  │                       ├─ speech normal / follow-up ──▶ JarvisConversationalBrain (resposta imediata)
  │                       ├─ hesitation ("Então...")     ──▶ HOLD_THINKING (silêncio respeitado)
  │                       ├─ micro-backchannel ("uhum")  ──▶ BACKCHANNEL_IGNORE (não corta áudio)
  │                       └─ agente / inspeção / status  ──▶ ToolRequest (non_blocking = True)
  │                                                            │
  ▼                                                            ▼
Captura & Turno LIVRES ◀── ToolProgress / PartialResult / FinalResult / ExecutionError / Cancellation
  │
  └──▶ JarvisConversationalBrain reinterpreta fatos reais para fala natural (sem ler markdown)
```

- **`ConversationalIntent`:** carrega `turn_id`, `raw_transcript`, `normalized_transcript`, `kind` (`conversation`, `agent_task`, `status_query`, `task_refinement`, `cancel_task`, `approval_decision`), `language`, `target_project` e `requires_lateral_tool`.
- **`ToolRequest`:** enviado de forma assíncrona (`non_blocking=True`) para [OpenJarvisLateralBridge](file:///Users/andregabry/Project/WisdAI/experiments/native-voice/runtime/openjarvis_bridge.py) sobre o projeto ativo real (ou encaminhado ao daemon/callback UDS do WisdAI quando `$WISDAI_HOST_UDS` está conectado).
- **`ToolProgress` & `PartialResult`:** atualizam o estado vivo (`files_inspected`, `symbols_found`, `phase`, `elapsed_ms`) sem interromper o microfone, permitindo que o usuário pergunte *"como está o andamento?"* no meio da análise.
- **`FinalResult`:** retorna apenas fatos verificados (ficheiros reais lidos, símbolos encontrados por regex/AST, branch Git real, CLIs presentes/ausentes). O `JarvisConversationalBrain` traduz esses dados em 1–3 frases conversacionais curtas.
- **`ExecutionError`:** falhas como diretório inexistente (`directory_not_found`) disparam erro honesto explícito sem fabricar resumo.
- **`Cancellation`:** interrupções normais de áudio (`BARGE_IN`, flush de playback em `0,96 ms`) preservam a tarefa agêntica em andamento; apenas comandos explícitos de cancelamento (`IntentKind.CANCEL_TASK`) abortam a tarefa lateral.

---

## 2. Garantias Preservadas com WisdAI & Agentes

1. **Paridade real de workspace e isolamento multi-projeto:** nunca utiliza `$HOME` como fallback silencioso quando o repositório não existe.
2. **Ground-truth agêntico rigoroso:** em testes iniciais da Fase 3, observamos que se o LLM pequeno (`Qwen3-1.7B`) respondia um turno livre após uma consulta sem os dados de agentes injetados, ele chegava a alucinar que `Claude Code` estaria instalado. Ao passar `OpenJarvisLateralBridge.cached_agents` + último resultado estruturado como contexto grounding por turno em [duplex_coordinator.py](file:///Users/andregabry/Project/WisdAI/experiments/native-voice/runtime/duplex_coordinator.py), a alucinação desapareceu completamente na re-execução validada.
3. **Compatibilidade plena com os 12 contratos `OpenJarvisToolName`:** pronto para plugar diretamente sobre `WisdAIHostClient` (`/v1/host/tool`) sem duplicar regras do `Workspace`.
