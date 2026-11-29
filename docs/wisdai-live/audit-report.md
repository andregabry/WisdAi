# Auditoria do código herdado

| Arquivo e ponto | Estado, causa e impacto | Correção ou validação |
|---|---|---|
| `WisdLiveCoordinator.startLiveSession` | O estado de escuta era emitido antes de o modelo carregar | Esperar `loaded` do motor selecionado. Validar inicialização, erro e troca de motor no app |
| `WisdLiveCoordinator.handleWorkerMessage` | Eventos de um turno cancelado ainda eram aceitos sem turno atual | Ignorar eventos cujo identificador difere do turno atual. Validar interrupção durante geração e despacho |
| `WisdLiveCoordinator.startWorkerProcess` | O encerramento inesperado do processo não alterava o estado do app | Observar término do processo atual e encerrar a captura. Validar falha e nova inicialização |
| `live_server.handle_request` | Carregamento explícito não compartilhava a exclusão mútua da inferência | Serializar o carregamento com a inferência. Validar troca de motor durante um turno |
| `Workspace.cleanupObsoleteLegacyVoiceDefaults` | Exclusão por prefixo abrangente em cada inicialização | Migração v1 com chaves conhecidas e teste de repetição e preservação |
| `windows/src/main/engine.js` | Fechamento incorreto do objeto JSON impedia o carregamento | Fechar o objeto e verificar sintaxe do código Electron |
| `WisdLiveAudioEngine` | Pipeline nativo implementado, com qualidade acústica e dispositivos ainda pendentes | Testar no app com microfone e saída reais |
| `WisdLiveCoreBridge` | Integração parcial com o Workspace, cobertura operacional incompleta | Verificar tarefas reais, permissões, eventos, cancelamento e transferência de contexto |
| `WisdLiveCoordinator.resolvePythonExecutablePath` | Inicialização depende de Python provisionado no perfil ou no laboratório | Validar provisionamento reproduzível e primeira instalação |
| PersonaPlex | Protótipo de medição parcial, sem integração validada | Testar modelo completo, PT-BR e memória em sessão prolongada |

A base publicada removeu o assistente anterior. O empacotamento atual aponta para `WisdAILiveRuntime` e o teste de estado cobre a preservação do Core. O relatório de remoção fica em [Fase 0](../voice-rebuild/phase-0-cleanup-report.md).
