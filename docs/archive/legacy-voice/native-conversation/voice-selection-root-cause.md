# Causa Raiz e Correção P0 da Seleção de Voz e Fallback Feminino

Este relatório registra as evidências exatas coletadas antes e depois do commit P0 [`8a310bb`](file:///Users/andregabry/Project/WisdAI/codex/desktop/macos/VoiceIdentityProfile.swift) na branch `feature/native-speech-to-speech-jarvis`.

---

## 1. Inventário de Vozes do macOS neste Equipamento (`AVSpeechSynthesisVoice`)

Inspeção direta via `AVSpeechSynthesisVoice.speechVoices()` neste Mac:
- **`pt-BR` instaladas:** `Luciana` (`com.apple.voice.compact.pt-BR.Luciana`, `gender = 2` feminino), `Sandra / Voz 2` (`gender = 2` feminino) e vozes Eloquence sintéticas legadas (`Eddy`, `Flo`, `Grandma`, `Grandpa`, `Reed`, `Rocko`, `Sandy`, `Shelley`, todas `gender = 0`).
- **`pt-PT` instaladas:** `Joana` (`gender = 2` feminino).
- **`en-GB` instaladas:** `Daniel` (`gender = 1` masculino).
- **Conclusão factual:** Este macOS possui **zero** vozes Apple naturais masculinas instaladas para `pt-BR`. Qualquer caminho que caísse em `AppleNaturalPCMStreamingTTSProvider` para `pt-BR` com preferência masculina acabava selecionando **Luciana (feminina)** pelo fallback do último bloco da função de busca.

---

## 2. Os 4 Caminhos de Fallback Silencioso Identificados

Logs capturados antes de `8a310bb` (`/tmp/wisdai-p0-audit`):

1. **`AppleNaturalPCMStreamingTTSProvider.selectBestNaturalVoice` ([VoiceGateway.swift](file:///Users/andregabry/Project/WisdAI/codex/desktop/macos/VoiceGateway.swift)):**
   - Saída observada ao solicitar `persona:jarvis` / `.male` em `.portugueseBR`:
     `APPLE_NATURAL_MALE_PTBR: com.apple.voice.compact.pt-BR.Luciana name=Luciana gender=2`
   - Ao final do método, caso nenhuma voz masculina fosse encontrada, o código escolhia a melhor voz disponível do idioma (`Luciana`).
2. **`VoiceController.resolveBestVoice` ([DesktopVoice.swift](file:///Users/andregabry/Project/WisdAI/codex/desktop/macos/DesktopVoice.swift)):**
   - Mesmo padrão em falas diretas do chat sem sessão do orquestrador:
     `LEGACY_VC_MALE_PTBR: com.apple.voice.compact.pt-BR.Luciana name=Luciana gender=2`.
3. **Defaults femininos em `SupertonicNeuralTTSProvider.resolvePreset` e `KokoroNeuralTTSProvider.resolvePreset` ([VoiceNeuralRuntime.swift](file:///Users/andregabry/Project/WisdAI/codex/desktop/macos/VoiceNeuralRuntime.swift)):**
   - Saída observada ao passar `"cedar"`, `"auto"` ou `"com.apple.voice.compact.pt-BR.Luciana"`:
     `RESOLVE 'cedar': Supertonic->supertonic:f1(sid=0,timbre=female) | Kokoro->pf_dora(sid=42,timbre=female)`.
4. **Dessincronia UI × Runtime (`perVoicePreferences` e `VoiceController.selectedVoiceID`):**
   - `AFTER_SELECT_JARVIS`: selecionar `.jarvis` restaurava `perVoicePreferences.jarvis = {"engineId":"kokoro_82m","speakerId":"pm_alex"}` (RTF `0,699`) em vez de `supertonic:m4` (RTF `0,246`), enquanto `selectedVoiceID` do `VoiceController` atualizava `speakerId` sem alinhar `engineId` (`AFTER_APPLE_ID_PICK: engine=kokoro_82m speaker=com.apple.voice.compact.pt-BR.Luciana activeProvider=kokoro_82m_local_onnx effPref=pm_alex`).
   - Sliders legados em `DesktopSettings.swift` (`Tom semitons`, `Intensidade metálica`, `Ressonância`) manipulavam propriedades que não tinham mais efeito acústico real no runtime limpo.

---

## 3. Correções P0 Aplicadas no Commit `8a310bb`

- **Separação explícita de estado de voz ([VoiceIdentityProfile.swift](file:///Users/andregabry/Project/WisdAI/codex/desktop/macos/VoiceIdentityProfile.swift)):**
  - `requestedVoice`, `configuredVoice`, `loadedVoice`, `effectiveVoice`.
  - Migração automática de `perVoicePreferences` incompatíveis ou femininas quando gênero masculino é solicitado; limpeza dos campos DSP fantasmas.
  - Sincronia bidirecional entre `VoiceController.selectedVoiceID` e `VoiceIdentityManager` (selecionar voz Apple atualiza `engineId = .appleNaturalPCM` sem reiniciar `AVAudioEngine`).
- **Bloqueio rígido de fallback masculino → feminino ([VoiceGateway.swift](file:///Users/andregabry/Project/WisdAI/codex/desktop/macos/VoiceGateway.swift), [VoiceNeuralRuntime.swift](file:///Users/andregabry/Project/WisdAI/codex/desktop/macos/VoiceNeuralRuntime.swift), [VoiceOrchestrator.swift](file:///Users/andregabry/Project/WisdAI/codex/desktop/macos/VoiceOrchestrator.swift), [DesktopVoice.swift](file:///Users/andregabry/Project/WisdAI/codex/desktop/macos/DesktopVoice.swift)):**
  - `VoiceGatewayError.maleVoiceUnavailable(engine:language:alternatives:)` lançado quando não há voz masculina compatível no motor Apple Natural.
  - `SupertonicNeuralTTSProvider.resolvePresetStrict` e `KokoroNeuralTTSProvider.resolvePreset(..., requiredGender:)` jamais resolvem gênero `.male` para `.f1` ou `.pfDora`.
  - Em tempo de reprodução no `VoiceOrchestrator`, se `AppleNatural` falhar por ausência de voz masculina, tenta apenas alternativas masculinas neurais locais instaladas (`Supertonic M4/M5`, `Kokoro pm_alex`), registrando `fallbackOccurred = true`; se nenhuma existir, aborta antes de reproduzir voz feminina e expõe botões de 1 clique em [DesktopSettings.swift](file:///Users/andregabry/Project/WisdAI/codex/desktop/macos/DesktopSettings.swift).
- **Sliders reais e Diagnóstico Seção 19 ([DesktopSettings.swift](file:///Users/andregabry/Project/WisdAI/codex/desktop/macos/DesktopSettings.swift), [VoiceHUDViews.swift](file:///Users/andregabry/Project/WisdAI/codex/desktop/macos/VoiceHUDViews.swift)):**
  - Sliders substituídos por parâmetros com efeito real: `Passos Flow Matching`, `Expressividade de texto` e `Ganho de saída`.
  - Adicionado `VoiceRealTimeDiagnosticsSnapshot` exibindo `requestedVoice`, `configuredVoice`, `loadedVoice`, `effectiveVoiceEngine`, `effectiveSpeaker`, `effectiveLanguage`, `speechToSpeechActive`, `fullDuplexActive`, `fallbackActive`, `fallbackReason`, `audioDeviceSummary`, `sessionID`, `turnID`, `memoryUsageSummary`, `firstAudioLatencyMs` e `interruptionLatencyMs`.
- **Preservação integral:** `VoiceNativeAudioEngine` (`VPIO Full-Duplex`, correção CoreAudio `-10875`, não reiniciar `AVAudioEngine` ao trocar speaker) mantido intacto e validado em **32 ciclos** consecutivos no `VoiceSmokeTests`.

---

## 4. Verificação Executada Após `8a310bb`

- `run-state-smoke.sh`: `PASS` (exit 0).
- `run-recovery-smoke.sh`: `PASS` (exit 0).
- `run-voice-smoke.sh`: `VOICE_SMOKE_ALL_PASS`, incluindo novo teste `PASS: P0 Strict Male Voice Selection, Anti-Female-Fallback & Section 19 Diagnostics`.
- `run-agentic-voice-e2e.sh`: `AGENTIC_VOICE_E2E_ALL_PASS` (Testes A–I reais com `agy`, `codex` e daemon OpenJarvis UDS).
- Nota transparente de empacotamento: `/Applications/WisdAI.app` (`0.7.1`, build 9) continua com o binário anterior a `8a310bb` até que a Fase 5 ou novo build de app seja autorizado após aprovação humana.
