# Auditoria do Runtime Atual (`feature/openjarvis-native-integration` @ `03d6a3b` + Correções P0 `8a310bb`)

Este documento responde objetivamente às 13 questões da Auditoria Inicial com base na inspeção direta do código-fonte e da execução real em **Apple M2 (`8 GB` RAM, macOS `27.0.1`, `10 GiB` livre em SSD)** neste Mac.

---

## 1. Ambiente, Binário Instalado vs. Workspace Auditado

- **Repositório / Branch base auditado:** `https://github.com/andregabry/WisdAi`, `feature/openjarvis-native-integration` @ `03d6a3bca04a20de169bf76fb20dad30d98b58fd` (preservada intacta).
- **Branch de trabalho atual:** `feature/native-speech-to-speech-jarvis` (correções P0 no commit `8a310bb`).
- **Versão instalada e em execução no macOS durante auditoria:** `/Applications/WisdAI.app` (`CFBundleShortVersionString = 0.7.1`, `CFBundleVersion = 9`), processo `PID 62024` (build anterior a `8a310bb`).
- **Dispositivos CoreAudio ativos medidos:**
  - Entrada padrão: `Microfone (MacBook Pro)` (`48000.0 Hz`, `7 ch` em modo VPIO Full-Duplex) + entrada auxiliar `Microfone do iPhone’s Andre|Gabry` (`48000 Hz`, `1 ch`, Continuidade).
  - Saída: `Alto-falantes (MacBook Pro)` (`48000.0 Hz`, `2 ch`).
  - Estado VPIO verificado ao vivo: `Operacional (VPIO Full-Duplex)`, `vpio=true`, `split=false`, `au='Initialized/Running (VPIO OSStatus=0)'`, `fault='none'`.

---

## 2. Respostas Diretas às 13 Questões de Auditoria (Baseline Pré-Fix + Pós-Fix P0)

| # | Questão | Achado real observado em execução |
| --- | --- | --- |
| **1** | **O que o WisdAI realmente executa ao abrir o modo voz?** | Inicializa `WisdVoiceOrchestrator` -> `VoiceNativeAudioEngine` (VPIO 48 kHz), `UnifiedLocalSTTCoordinator` (`SpeechAnalyzer` nativo se disponível em `pt_BR`/`pt_PT` ou OpenJarvis STT), e aciona `OpenJarvisProcessManager.ensureStarted()` sobre UDS (`oj-<pid>.sock` + `host-<pid>.sock`), carregando `llama-server` Metal com `Qwen3-1.7B-Q4_K_M.gguf` e `SherpaOnnxCleanTTSBackend`. |
| **2** | **Qual modelo de voz realmente carregado na RAM?** | Em produção (`local.wisdai.desktop`), `wisdai.voice.unifiedConfig.v5` apontava para `identityId="ultron_br"`, `engineId="supertonic_3"`, `speakerId="supertonic:m5"`. O `perVoicePreferences.jarvis` persistido apontava para `engineId="kokoro_82m"`, `speakerId="pm_alex"` (RTF `0,699`), enquanto o runtime carregava `Qwen3-1.7B-Q4_K_M` (`llama-server` RSS ~`1,38–1,58 GB`) + `sherpa-onnx` (`Supertonic-3` ~`139 MB` em disco / `Kokoro-82M` ~`182 MB`). |
| **3** | **Speech-to-Speech nativo está ativo?** | **Não.** `speechToSpeechActive = false`. Embora exista o rótulo `WisdExecutionMode` / `NativeS2SRuntimeProbe`, nenhuma arquitetura S2S áudio-para-áudio (`PersonaPlex`, `Moshi`, `MiniCPM-o`, `Qwen-Omni`) roda localmente. |
| **4** | **OpenJarvis usa pipeline modular tradicional?** | **Sim.** Opera estritamente como `Áudio Mic -> STT (SpeechAnalyzer / FasterWhisper) -> Texto -> OpenJarvis Qwen3-1.7B SSE Texto -> Sentenças -> Supertonic/Kokoro/Apple TTS Texto->Áudio`. Além disso, `POST /v1/wisdai/synthesize` no daemon Python não era chamado em sessão ao vivo — o Swift acionava `SupertonicNeuralTTSProvider`/`Kokoro`/`Apple` diretamente para alimentar o `outputJitterBuffer`. |
| **5** | **Qual LLM é utilizado no momento?** | Local gratuito padrão: `Qwen3-1.7B-Q4_K_M.gguf` via `llama-server` (`llama-cpp-b12809-metal`, `-ngl 99`, `ctx 4096`). Nenhuma API paga roda sem opt-in explícito em `VoicePolicyPreferences`. |
| **6** | **Qual STT está em execução?** | Primário nativo macOS: `SpeechAnalyzerOnDeviceSTTProvider` (`SpeechAnalyzer` / `SpeechTranscriber` com `pt_BR` e `pt_PT` suportados em disco, `reqNetConsent=false`), com suporte auxiliar no OpenJarvis para `FasterWhisperBackend` (`Systran/faster-whisper-base` `int8` com hotwords). |
| **7** | **Qual TTS efetivamente gera o áudio ouvido?** | Em turnos do orquestrador: `SupertonicNeuralTTSProvider` (`44,1 kHz`) ou `KokoroNeuralTTSProvider` (`24 kHz`), com fallback para `AppleNaturalPCMStreamingTTSProvider`. Em falas diretas do `VoiceController` fora de sessão ativa do orquestrador (ou seleção Apple sem neural pronto), caía em `AVSpeechSynthesizer` / `AppleNaturalPCM` selecionando `com.apple.voice.compact.pt-BR.Luciana` (**feminina**). |
| **8** | **Por que seleciona voz masculina e reproduz feminina?** | Auditoria ao vivo (`/tmp/wisdai-p0-audit`) comprovou **4 falhas encadeadas** antes do commit `8a310bb`: (a) `AppleNaturalPCMStreamingTTSProvider.selectBestNaturalVoice` para `.portugueseBR` caía em fallback para `Luciana (gender=2)` mesmo com `persona:jarvis`/`.male` (este Mac não tem voz Apple `pt-BR` masculina não-Eloquence); (b) `DesktopVoice.resolveBestVoice` tinha o mesmo fallback; (c) `SupertonicNeuralTTSProvider.resolvePreset("cedar" / "auto" / Luciana)` e `KokoroNeuralTTSProvider.resolvePreset("cedar" / "auto" / Luciana)` caíam silenciosamente em `f1` e `pf_dora` (**femininas**); (d) `VoiceController.selectedVoiceID` e `VoiceOrchestrator.selectedVoiceIdentifier` dessincronizavam com `UnifiedVoiceConfig`. |
| **9** | **Seleção de voz altera o speaker no runtime?** | Antes de `8a310bb`, alterar `VoiceController.selectedVoiceID` para um ID Apple mudava apenas `speakerId`, deixando `engineId = kokoro_82m` e `effectiveTTSVoicePreference() = pm_alex` (divergência UI vs runtime). Após `8a310bb`, há sincronia simétrica em `VoiceIdentityManager` + bloqueio explícito de fallback feminino. Controles legados (`toneSemitones`, `metallicIntensity`, `resonance`) eram **fantasmas** (ignorados no DSP limpo após remoção do `VoiceStudioDSPProcessor`) e foram removidos em `DesktopSettings.swift`. |
| **10** | **Como está estruturada a escuta contínua e VAD?** | Em `03d6a3b`, `VoiceNativeAudioEngine` mantinha `VPIO Full-Duplex` ativo e barge-in rápido (`< 1 ms`), **porém** `VoiceOrchestrator.swift:1597` e `:2176` bloqueavam o consumo de áudio/STT sempre que `state == .processing || state == .consultingAgent`. Ou seja: enquanto ferramentas rodavam, o usuário não conseguia interromper ou refinar até transição de estado. Ademais, `VoiceBehaviorEngine` e `VoiceVocalizationCache` haviam sido removidos, deixando zero escuta ativa/backchanneling em runtime. |
| **11** | **Como OpenJarvis consulta os agentes do WisdAI?** | Via servidor UDS `OpenJarvisHostCallbackServer` (`host-<pid>.sock`) implementando 12 `BaseTool` no `@MainActor Workspace` (`OpenJarvisWorkspaceAdapter.swift`), despachando via `submitUnifiedMessage(..., source: .voice)` para `Antigravity` (`agy`), `Codex` (`codex app-server`) e reportando ausência honesta de `Claude Code`. Na conclusão de agentes, [WisdCode.swift](file:///Users/andregabry/Project/WisdAI/codex/desktop/macos/WisdCode.swift) ainda passava relatórios longos por `VoicePresentationEngine.composeSpokenSummary`, um limpador regex determinístico de 2–3 linhas que lia o texto como resposta de chat em vez de reinterpretá-lo oralmente via persona JARVIS. |
| **12** | **Qual arquitetura é realmente executada durante conversa?** | Fluxo sequencial por turno: `VPIO Capture -> Turn-end -> SpeechAnalyzer/Whisper -> HTTP SSE /v1/wisdai/voice/stream -> Qwen3-1.7B + Tools (12 contratos) -> Sentence Splitter -> Supertonic-3 / Kokoro -> JitterBuffer`. Não há fluxo acústico contínuo bidirecional modelo-a-modelo. |
| **13** | **Qual uso real de RAM, CPU e SSD medido?** | Ativos em `~/Library/Application Support/WisdAI/Voice` somam **1,45 GB** + `OpenJarvis/venv` **257 MB** + cache HF `faster-whisper-base` **451 MB**. Em operação: `llama-server` Qwen3-1.7B Metal **~1,38–1,58 GB RSS**, daemon OpenJarvis pré-STT **139,7 MB RSS** / pós-Whisper warm **470,6 MB RSS** (~`1,85–2,05 GB` combinados fora o app Swift). Memória livre total do host: **8 GB**, disco livre atual: **10 GiB**. |

---

## 3. Veredito da Auditoria

O sentimento do usuário de que *"continua artificial / lendo respostas de chat / ouço voz feminina"* decorre de causas técnicas exatas e mensuráveis:
1. Falhas reais de seleção e fallback silencioso (`Apple Natural` -> `Luciana`, `Supertonic` -> `f1`, `Kokoro` -> `pf_dora`, UI desincronizada) — **corrigidas em P0 (`8a310bb`)**.
2. Arquitetura estritamente por turnos texto-para-texto sem stream acústico contínuo, bloqueando STT em `.processing`/`.consultingAgent` e lendo trechos estáticos de markdown na volta dos agentes.
3. Ausência de modelos S2S nativos leves compatíveis com PT-BR e `8 GB` RAM no ecossistema atual (detalhado em [speech-to-speech-research.md](file:///Users/andregabry/Project/WisdAI/docs/voice/native-conversation/speech-to-speech-research.md)).
