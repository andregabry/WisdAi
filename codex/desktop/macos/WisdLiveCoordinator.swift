import AppKit
import Darwin
import Foundation
import NaturalLanguage
import OSLog
#if canImport(FoundationModels)
import FoundationModels

@available(macOS 26.0, *)
@Generable
private struct WisdLiveLocalDecision {
    @Generable
    enum Intent {
        case conversation, generalQuestion, search, projectStatus, taskStatus, execution,
             delegation, cancellation, confirmation, correction, negation, topicChange, other
    }

    var intent: Intent
    @Guide(description: "Resposta final curta em português brasileiro para conversa ou pergunta geral. String vazia para operações e dados atuais.")
    var reply: String
}
#endif

public enum WisdLiveSessionPhase: String, Equatable, Sendable {
    case idle = "Inativo"
    case loadingEngine = "Carregando motor MLX"
    case ready = "Motor pronto, aguardando microfone"
    case listening = "Escutando"
    case processing = "Processando"
    case speaking = "Falando"
    case interrupted = "Interrompido"
    case stopping = "Encerrando"
    case executingTask = "Executando tarefa"
    case pausedResourceLimit = "Pausado por memória/térmica"
    case error = "Erro"
}

public struct WisdLiveTranscriptItem: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public let role: String // "Você" | "JARVIS" | "ULTRON" | "Sistema"
    public let text: String
    public let taskState: WisdLiveTaskLifecycleState?

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        role: String,
        text: String,
        taskState: WisdLiveTaskLifecycleState? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.role = role
        self.text = text
        self.taskState = taskState
    }
}

public struct WisdLiveToolInvocation: Equatable, Sendable {
    public let name: String
    public let arguments: [String: String]
}

/// Manages the local Python MLX live speech daemon and real-time audio/telemetry events.
@MainActor
public final class WisdLiveCoordinator: ObservableObject {
    @Published public var isSessionActive = false
    @Published public private(set) var isSessionPresented = false
    @Published public private(set) var phase: WisdLiveSessionPhase = .idle
    @Published public private(set) var statusBanner: String?
    @Published public private(set) var hardwareSnapshot: WisdLiveHardwareSnapshot
    @Published public private(set) var compatibilityReports: [WisdLiveEngineCompatibilityReport] = []
    @Published public private(set) var peakMetalMB: Double = 0
    @Published public private(set) var lastEndOfSpeechToRenderMs: Double?
    @Published public private(set) var sentVoiceTurns = 0
    @Published public private(set) var recognizedVoiceTurns = 0
    @Published public private(set) var receivedVoiceChunks = 0
    @Published public private(set) var pipelineEvents: [String] = []
    private var pipelineSessionID = UUID()
    private var detectedSpeech = false
    private var lastVoicedSample = 0
    private var lastVoicedAt: UInt64?
    private var renderedUtteranceEndedAt: UInt64?
    private var pendingTaskAnnouncements: [String] = []
    private var preRollPCM: [Float] = []
    private var probedPlainInput = false
    private var discardedCaptureFrames = 0
    private var renderedTurnID: String?
    private var enqueuedPlaybackTurnID: String?
    private let pipelineClock = ISO8601DateFormatter()
    private let pipelineLogger = Logger(subsystem: "local.wisdai.desktop", category: "LivePipeline")

    private func recordPipeline(_ step: String, result: String = "ok") {
        let timestamp = pipelineClock.string(from: Date())
        let event = "\(timestamp) session=\(pipelineSessionID.uuidString) step=\(step) result=\(result)"
        pipelineEvents.append(event)
        pipelineLogger.notice("\(event, privacy: .public)")
        if pipelineEvents.count > 200 { pipelineEvents.removeFirst() }
    }

    @Published var microphoneTestMode = "VPIO"
    @Published private(set) var microphoneTestState: String?
    @Published private(set) var microphoneTestMeter: Float = 0
    @Published private(set) var microphoneTestReading = "Aguardando amostras"
    @Published private(set) var microphoneTestConverter = "—"
    private var microphoneTestTask: Task<Void, Never>?

    func toggleMicrophoneTest() {
        if microphoneTestState != nil {
            stopMicrophoneTest()
            return
        }
        guard !isSessionPresented else { return }
        pipelineSessionID = UUID()
        pipelineEvents.removeAll()
        let mode = microphoneTestMode
        microphoneTestState = "Iniciando"
        microphoneTestMeter = 0
        microphoneTestReading = "Aguardando amostras"
        microphoneTestConverter = mode == "Direto" ? "Ignorado no teste direto" : "Aguardando amostras"
        recordPipeline("diagnostic.microphone.start", result: mode)
        audioEngine.onCaptureDiagnostic = { [weak self] step, detail in
            guard let self else { return }
            self.recordPipeline(step, result: detail)
            if step == "capture.tap" || step == "capture.direct_tap" {
                let fields = detail.split(separator: ",")
                func metric(_ key: String) -> String {
                    fields.first { $0.hasPrefix(key + "=") }.map { String($0.dropFirst(key.count + 1)) } ?? "—"
                }
                let db = metric("dbfs")
                self.microphoneTestMeter = Float(max(0, min(1, ((Double(db) ?? -80) + 80) / 80)))
                self.microphoneTestReading = "\(db) dBFS · pico \(metric("peak"))"
            } else if step == "capture.converter_output" {
                self.microphoneTestConverter = detail.split(separator: ",").filter { $0.hasPrefix("status=") || $0.hasPrefix("samples=") }.joined(separator: " · ")
            }
        }
        audioEngine.onRouteFailure = { [weak self] detail in
            self?.microphoneTestState = detail
            self?.recordPipeline("diagnostic.microphone.route_failed")
        }
        microphoneTestTask = Task {
            let started = await audioEngine.start(voiceProcessing: mode == "VPIO", tapOnly: mode == "Direto")
            guard !Task.isCancelled else { return }
            microphoneTestState = started ? "Capturando" : audioEngine.lastAudioError ?? "Falha ao iniciar"
            recordPipeline("diagnostic.microphone.engine", result: started ? "running" : "failed")
        }
    }

    func stopMicrophoneTest() {
        guard microphoneTestState != nil else { return }
        microphoneTestTask?.cancel()
        microphoneTestTask = nil
        audioEngine.stop()
        audioEngine.onCaptureDiagnostic = nil
        audioEngine.onRouteFailure = nil
        recordPipeline("diagnostic.microphone.stop")
        microphoneTestState = nil
    }

    func copyPipelineReport() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(pipelineEvents.joined(separator: "\n"), forType: .string)
    }

    func testPipelinePlayback() {
        guard phase == .listening, audioEngine.playbackEnabled else { return }
        recordPipeline("diagnostic.playback_requested")
        cancelActiveGeneration()
        speakText(selectedLanguage == .enUS ? "This is a sound test." : "Este é um teste de áudio.",
                  turnID: UUID().uuidString)
    }
    @Published public private(set) var transcript: [WisdLiveTranscriptItem] = []

    @Published public var selectedPersonalityID: String {
        didSet { UserDefaults.standard.set(selectedPersonalityID, forKey: Self.personalityDefaultsKey) }
    }
    public let selectedLanguage: WisdLiveLanguage = .ptBR
    @Published public var selectedEngine: WisdLiveEngineKind {
        didSet {
            UserDefaults.standard.set(selectedEngine.rawValue, forKey: Self.engineDefaultsKey)
            if isSessionActive && workerProcess?.isRunning == true {
                cancelActiveGeneration()
                _ = audioEngine.abortPlaybackForBargeIn()
                utterancePCMBuffer.removeAll()
                phase = .loadingEngine
                sendLoadCommand()
                watchStartup()
            }
        }
    }
    @Published public var privacyPolicy: WisdLivePrivacyPolicy {
        didSet {
            if let data = try? JSONEncoder().encode(privacyPolicy) {
                UserDefaults.standard.set(data, forKey: Self.privacyDefaultsKey)
            }
            if !privacyPolicy.persistTranscripts {
                UserDefaults.standard.removeObject(forKey: Self.transcriptDefaultsKey)
            }
        }
    }

    public let audioEngine = WisdLiveAudioEngine()

    private weak var workspace: Workspace?
    private var coreBridge: WisdLiveCoreBridge?
    private var workerProcess: Process?
    private var stdinHandle: FileHandle?
    private var stdoutTask: Task<Void, Never>?
    private var telemetryTimer: Task<Void, Never>?
    private var memoryPressureSource: DispatchSourceMemoryPressure?
    private var utterancePCMBuffer: [Float] = []
    private var currentTurnID: String?
    private var currentGenerationID: String?
    private var generationProjectPath: String?
    private var pendingVoiceAction: (call: [String: Any], conversationID: String?,
                                     projectPath: String?, expires: ContinuousClock.Instant)?
    private var nextAudioChunkIndex = 0
    private var acceptsAudioChunks = false
    private var acceptedToolCalls = false
    private var workerConnectionID = UUID()
    private var sentMemoryWarning = false
    private var sessionStartTask: Task<Void, Never>?
    private var startupTimeout: Task<Void, Never>?
    private var responseTimeout: Task<Void, Never>?
    private var synthesisFinished = false
    private var greetedInSession = false
    private var submittedAudioAt: UInt64?
    private var resourceRecoveryTask: Task<Void, Never>?
    private var attemptedResourceRecovery = false
    private var voiceThreadID: String?
    private var voiceThreadProjectPath: String?
    private var eventBusHooked = false

    private static let personalityDefaultsKey = "wisdai.live.personalityID"
    private static let engineDefaultsKey = "wisdai.live.engine"
    private static let privacyDefaultsKey = "wisdai.live.privacyPolicy"
    private static let transcriptDefaultsKey = "wisdai.live.recentTranscript"

    public var currentPersonality: WisdLivePersonalityProfile {
        WisdLivePersonalityProfile.profile(id: selectedPersonalityID)
    }

    public var currentVoiceIdentity: WisdLiveVoiceIdentity {
        let vid = currentPersonality.defaultVoiceID
        return WisdLiveVoiceIdentity.allBuiltIn.first(where: { $0.id == vid }) ?? .jarvisPTBR
    }

    deinit {
        memoryPressureSource?.cancel()
    }

    init(workspace: Workspace? = nil) {
        let initialHardware = WisdLiveHardwareInspector.captureSnapshot()
        self.hardwareSnapshot = initialHardware

        let savedPersonality = UserDefaults.standard.string(forKey: Self.personalityDefaultsKey) ?? WisdLivePersonalityProfile.jarvis.id
        self.selectedPersonalityID = savedPersonality

        let savedEngineRaw = UserDefaults.standard.string(forKey: Self.engineDefaultsKey)
        self.selectedEngine = savedEngineRaw.flatMap(WisdLiveEngineKind.init(rawValue:))
            ?? WisdLiveHardwareInspector.recommendedDefaultEngine(for: WisdLiveLanguage.ptBR.rawValue, snapshot: initialHardware)

        if let data = UserDefaults.standard.data(forKey: Self.privacyDefaultsKey),
           let decoded = try? JSONDecoder().decode(WisdLivePrivacyPolicy.self, from: data) {
            self.privacyPolicy = decoded
        } else {
            self.privacyPolicy = WisdLivePrivacyPolicy()
        }

        if privacyPolicy.persistTranscripts,
           let data = UserDefaults.standard.data(forKey: Self.transcriptDefaultsKey),
           let savedItems = try? JSONDecoder().decode([WisdLiveTranscriptItem].self, from: data) {
            self.transcript = savedItems
        }

        self.workspace = workspace
        if let workspace {
            self.coreBridge = WisdLiveCoreBridge(workspace: workspace)
            attachCoreEventObserver(workspace: workspace)
        }
        refreshHardwareAndCompatibility()
        setupAudioCallbacks()
        setupMemoryPressureGuard()
    }

    func attachWorkspace(_ workspace: Workspace) {
        self.workspace = workspace
        self.coreBridge = WisdLiveCoreBridge(workspace: workspace)
        attachCoreEventObserver(workspace: workspace)
    }

    public func switchPersonality(to id: String) {
        selectedPersonalityID = id
        let profile = WisdLivePersonalityProfile.profile(id: id)
        appendTranscript(
            role: "Sistema",
            text: "Personalidade alternada para \(profile.name) mantendo projetos, histórico e tarefas em execução intactos."
        )
    }

    public func refreshHardwareAndCompatibility() {
        let snap = WisdLiveHardwareInspector.captureSnapshot()
        hardwareSnapshot = snap
        compatibilityReports = WisdLiveEngineKind.allCases.map {
            WisdLiveHardwareInspector.evaluateCompatibility(
                for: $0,
                languageCode: selectedLanguage.rawValue,
                snapshot: snap
            )
        }
    }

    public func compatibilityReport(for engine: WisdLiveEngineKind) -> WisdLiveEngineCompatibilityReport? {
        compatibilityReports.first(where: { $0.engine == engine })
    }

    public func presentSession() {
        guard !isSessionPresented else { return }
        stopMicrophoneTest()
        pipelineSessionID = UUID()
        pipelineEvents.removeAll()
        pendingTaskAnnouncements.removeAll()
        pendingVoiceAction = nil
        lastVoicedAt = nil
        lastVoicedSample = 0
        audioEngine.onCaptureDiagnostic = { [weak self] step, detail in self?.recordPipeline(step, result: detail) }
        detectedSpeech = false
        preRollPCM.removeAll()
        probedPlainInput = false
        discardedCaptureFrames = 0
        renderedTurnID = nil
        recordPipeline("session.requested")
        isSessionPresented = true
        attemptedResourceRecovery = false
        greetedInSession = false
        sentVoiceTurns = 0
        recognizedVoiceTurns = 0
        receivedVoiceChunks = 0
        lastEndOfSpeechToRenderMs = nil
        transcript.removeAll()
        voiceThreadID = workspace?.selected
        voiceThreadProjectPath = workspace?.project?.path
        sessionStartTask = Task { await startLiveSession() }
    }

    public func dismissSession() {
        if isSessionPresented { recordPipeline("session.closed") }
        isSessionPresented = false
        sessionStartTask?.cancel()
        sessionStartTask = nil
        resourceRecoveryTask?.cancel()
        resourceRecoveryTask = nil
        voiceThreadID = nil
        voiceThreadProjectPath = nil
        transcript.removeAll()
        stopLiveSession()
    }

    private func startLiveSession() async {
        guard !Task.isCancelled, isSessionPresented, !isSessionActive, phase != .loadingEngine else { return }
        refreshHardwareAndCompatibility()

        if let report = compatibilityReport(for: selectedEngine),
           case .incompatible(let reason, let alts) = report.state {
            let altText = alts.map(\.displayName).joined(separator: ", ")
            statusBanner = "Motor incompatível: \(reason) Alternativas compatíveis: \(altText)"
            phase = .error
            return
        }

        if hardwareSnapshot.shouldPauseHeavyInference {
            pauseForResources("Memória ou temperatura crítica informada pelo macOS.")
            return
        }

        phase = .loadingEngine
        statusBanner = nil
        recordPipeline("session.starting")
        watchStartup()

        do {
            try startWorkerProcess()
            let startingWorker = workerProcess
            let audioStarted = await audioEngine.start()
            recordPipeline("microphone.authorization", result: audioEngine.microphoneAuthorizationDiagnostic)
            recordPipeline("audio.engine", result: audioStarted ? "running" : "failed")
            guard !Task.isCancelled, isSessionPresented, workerProcess === startingWorker else { return }
            guard audioStarted else {
                failSession(audioEngine.lastAudioError ?? "Erro ao inicializar a captura de áudio.")
                return
            }
            isSessionActive = true
            recordPipeline("audio.formats", result: "input=\(Int(audioEngine.inputDeviceSampleRate)),capture=16000,output=\(Int(audioEngine.outputDeviceSampleRate)),render=24000,vpio=\(audioEngine.isVPIOActive)")
            sendLoadCommand()
            startTelemetryMonitor()
        } catch {
            failSession("Falha ao iniciar servidor MLX do WisdAI Live: \(error.localizedDescription)")
        }
    }

    public func stopLiveSession() {
        phase = .stopping
        startupTimeout?.cancel()
        startupTimeout = nil
        telemetryTimer?.cancel()
        telemetryTimer = nil
        cancelActiveGeneration()
        audioEngine.stop()
        stopWorkerProcess()
        utterancePCMBuffer.removeAll()
        preRollPCM.removeAll()
        detectedSpeech = false
        lastVoicedSample = 0
        lastVoicedAt = nil
        pendingTaskAnnouncements.removeAll()
        pendingVoiceAction = nil
        isSessionActive = false
        phase = .idle
    }

    public func clearTranscriptHistory() {
        transcript.removeAll()
        UserDefaults.standard.removeObject(forKey: Self.transcriptDefaultsKey)
    }

    public func submitSimulatedUtteranceText(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        synchronizeVoiceThread()
        appendTranscript(role: "Você", text: trimmed)
        Task { await handleUserUtteranceText(trimmed) }
    }

    private func watchStartup() {
        startupTimeout?.cancel()
        startupTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(45), clock: SuspendingClock())
            guard !Task.isCancelled, let self else { return }
            switch self.phase {
            case .loadingEngine:
                self.failSession("O motor ou a permissão do microfone não respondeu em 45 segundos.")
            case .ready:
                self.failSession("O motor carregou, mas o microfone não entregou quadros PCM.")
            default:
                break
            }
        }
    }

    private func failSession(_ detail: String) {
        recordPipeline("session.failed", result: phase.rawValue)
        sessionStartTask?.cancel()
        resourceRecoveryTask?.cancel()
        stopLiveSession()
        statusBanner = detail
        phase = .error
    }

    private func markListeningWhenReady() {
        guard phase == .ready, audioEngine.isRunning, audioEngine.hasCaptureSignal else { return }
        startupTimeout?.cancel()
        startupTimeout = nil
        recordPipeline("capture.physical_pcm", result: "samples=\(audioEngine.captureFrames)")
        phase = .listening
        if !greetedInSession {
            greetedInSession = true
            let greeting = "Oi. Pode falar."
            speakText(greeting, turnID: UUID().uuidString)
        }
    }

    private func setupAudioCallbacks() {
        audioEngine.onCaptureFrame16k = { [weak self] frame, signal in
            guard let self, self.isSessionActive,
                  self.phase != .loadingEngine, self.phase != .error else { return }
            self.markListeningWhenReady()
            if self.phase == .interrupted { self.phase = .listening }
            switch signal {
            case .bargeInDetected:
                self.handleUserBargeIn(initialFrame: frame)
            case .speechOngoing, .hesitationPause, .continuingSilence:
                if !self.detectedSpeech {
                    self.detectedSpeech = true
                    self.recordPipeline("vad.speech")
                    self.utterancePCMBuffer.append(contentsOf: self.preRollPCM)
                    self.preRollPCM.removeAll(keepingCapacity: true)
                }
                self.utterancePCMBuffer.append(contentsOf: frame)
                if case .speechOngoing = signal {
                    self.lastVoicedSample = self.utterancePCMBuffer.count
                    self.lastVoicedAt = DispatchTime.now().uptimeNanoseconds
                }
                if self.utterancePCMBuffer.count >= 30 * Int(WisdLiveAudioEngine.captureSampleRate) {
                    self.recordPipeline("vad.endpoint", result: "reason=buffer_limit")
                    self.flushUtteranceToWorker()
                }
            case .endOfTurn(let spokenMs):
                self.recordPipeline("vad.endpoint", result: "reason=pause,speech_ms=\(spokenMs)")
                self.flushUtteranceToWorker()
            case .discardShortTurn:
                if self.detectedSpeech && self.utterancePCMBuffer.count >= 640 {
                    self.recordPipeline("vad.discarded_short_turn")
                }
                self.detectedSpeech = false
                self.lastVoicedSample = 0
                self.lastVoicedAt = nil
                self.discardedCaptureFrames += self.utterancePCMBuffer.count
                self.utterancePCMBuffer.removeAll(keepingCapacity: true)
            case .silence:
                self.preRollPCM.append(contentsOf: frame)
                let excess = self.preRollPCM.count - 2_560
                if excess > 0 {
                    self.discardedCaptureFrames += excess
                    self.preRollPCM.removeFirst(excess)
                }
            }
        }
        audioEngine.onPlaybackStarted = { [weak self] in
            guard let self, self.isSessionActive, let turnID = self.currentTurnID,
                  self.enqueuedPlaybackTurnID == turnID,
                  self.phase == .processing || self.phase == .speaking else { return }
            if self.workspace?.project?.path != self.generationProjectPath || self.workspace?.selected != self.voiceThreadID {
                self.cancelActiveGeneration()
                self.synchronizeVoiceThread()
                self.phase = .listening
                return
            }
            self.responseTimeout?.cancel()
            self.responseTimeout = nil
            if turnID != self.renderedTurnID {
                self.renderedTurnID = turnID
                self.recordPipeline("playback.core_audio_render")
            }
            if let submitted = self.submittedAudioAt {
                let elapsed = Double(DispatchTime.now().uptimeNanoseconds - submitted) / 1_000_000
                self.lastEndOfSpeechToRenderMs = elapsed
                self.recordPipeline("response.latency", result: String(format: "submit_to_render_ms=%.0f", elapsed))
                self.submittedAudioAt = nil
                if let end = self.renderedUtteranceEndedAt {
                    let fullLatency = Double(DispatchTime.now().uptimeNanoseconds - end) / 1_000_000
                    self.recordPipeline("response.endpoint_latency", result: String(format: "last_voice_frame_to_render_ms=%.0f", fullLatency))
                    self.renderedUtteranceEndedAt = nil
                }
            }
            self.phase = .speaking
        }
        audioEngine.onPlaybackDrained = { [weak self] in
            guard let self, self.isSessionActive, self.phase == .speaking else { return }
            self.phase = self.synthesisFinished ? .listening : .processing
            self.deliverPendingTaskAnnouncement()
        }
        audioEngine.onRouteFailure = { [weak self] detail in self?.failSession(detail) }
    }

    public func toggleMicrophone() {
        let muted = !audioEngine.isMuted
        audioEngine.setMuted(muted)
        if muted {
            detectedSpeech = false
            lastVoicedAt = nil
            lastVoicedSample = 0
            utterancePCMBuffer.removeAll(keepingCapacity: true)
            preRollPCM.removeAll(keepingCapacity: true)
        }
    }

    private func handleUserBargeIn(initialFrame: [Float]) {
        recordPipeline("playback.interrupted")
        let cancelMs = audioEngine.abortPlaybackForBargeIn()
        cancelActiveGeneration()
        if utterancePCMBuffer.isEmpty { utterancePCMBuffer.append(contentsOf: preRollPCM) }
        preRollPCM.removeAll(keepingCapacity: true)
        utterancePCMBuffer.append(contentsOf: initialFrame)
        detectedSpeech = true
        lastVoicedSample = utterancePCMBuffer.count
        lastVoicedAt = DispatchTime.now().uptimeNanoseconds
        recordPipeline("playback.barge_stop", result: String(format: "buffer_cancel_ms=%.3f", cancelMs))
        phase = .interrupted
        statusBanner = String(format: "Interrupção detectada (%.1f ms)", cancelMs)
    }

    private func cancelActiveGeneration() {
        if let process = codexConversationProcess, process.isRunning { process.terminate() }
        codexConversationProcess = nil
        localDecisionTask?.cancel()
        localDecisionTask = nil
        languageRetryRequest = nil
        responseTimeout?.cancel()
        responseTimeout = nil
        submittedAudioAt = nil
        renderedUtteranceEndedAt = nil
        enqueuedPlaybackTurnID = nil
        guard let turnID = currentTurnID else { return }
        audioEngine.discardPendingPlayback()
        currentTurnID = nil
        currentGenerationID = nil
        generationProjectPath = nil
        acceptsAudioChunks = false
        sendWorkerJSON(["op": "cancel", "turn_id": turnID])
    }

    private func watchResponse(_ turnID: String) {
        responseTimeout?.cancel()
        responseTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(25), clock: SuspendingClock())
            guard !Task.isCancelled, let self, self.currentTurnID == turnID else { return }
            self.failSession("O turno de voz não chegou ao alto-falante em 25 segundos.")
        }
    }

    private func flushUtteranceToWorker() {
        guard !utterancePCMBuffer.isEmpty else { return }
        // Keep a short tail for final consonants and discard only the endpoint wait.
        let retainedSamples = lastVoicedSample > 0 ? min(utterancePCMBuffer.count, lastVoicedSample + 2_560) : utterancePCMBuffer.count
        let audioToSend = Array(utterancePCMBuffer.prefix(retainedSamples))
        let tailDiscarded = utterancePCMBuffer.count - retainedSamples
        let utteranceEndedAt = lastVoicedAt
        lastVoicedAt = nil
        lastVoicedSample = 0
        utterancePCMBuffer.removeAll(keepingCapacity: true)

        synchronizeVoiceThread()
        cancelActiveGeneration()
        renderedUtteranceEndedAt = utteranceEndedAt
        let turnID = UUID().uuidString
        currentTurnID = turnID
        submittedAudioAt = DispatchTime.now().uptimeNanoseconds
        sentVoiceTurns += 1
        detectedSpeech = false
        recordPipeline("vad.end_of_turn", result: "samples=\(audioToSend.count)")
        let stats = WisdPCMStatistics.mono(audioToSend)
        recordPipeline("capture.runtime_input", result: stats.summary(rate: 16000, channels: 1, pcm: "f32"))
        phase = .processing
        watchResponse(turnID)

        let data = audioToSend.withUnsafeBufferPointer { Data(buffer: $0) }
        recordPipeline("turn.prepared", result: "trimmed_tail_samples=\(tailDiscarded)")
        sendWorkerJSON([
            "op": "process_audio_turn",
            "turn_id": turnID,
            "engine": selectedEngine.rawValue,
            "sample_rate": 16000,
            "pcm_f32_b64": data.base64EncodedString(),
            "language_name": selectedLanguage.engineLanguageName,
            "transcribe_only": true,
            "normalize_input": true,
        ])
    }

    static let automaticLocalModelKey = "wisdai.live.automaticLocalModel"
    private var codexConversationProcess: Process?

    private func askCodex(_ question: String, turnID: String) {
        guard privacyPolicy.allowCloudEscalation else {
            speakText("Ative consultas ao Codex nos ajustes do Live para enviar essa pergunta.", turnID: turnID)
            return
        }
        guard !question.isEmpty, question.count <= 800, let workspace,
              let account = workspace.selectedAccount, account.provider == .openai, account.isActive,
              let sessionID = account.sessionID,
              workspace.accountChoices.contains(where: {
                  $0.active && $0.id == sessionID && $0.workspaceID == account.workspaceID
              }),
              let binary = Bundle.main.url(forAuxiliaryExecutable: "codex") else {
            speakText("Selecione no composer a mesma conta ChatGPT ativa no Codex e tente novamente.", turnID: turnID)
            return
        }
        let model = workspace.selectedModel
        guard workspace.quotaStore.availability(accountID: account.id, modelID: model, account: account) != .exhausted else {
            speakText("O modelo selecionado no Codex atingiu o limite da conta.", turnID: turnID)
            return
        }
        let process = Process()
        let input = Pipe()
        let output = Pipe()
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("wisd-live-codex-" + UUID().uuidString)
        let schema = scratch.appendingPathComponent("reply-schema.json")
        process.executableURL = binary
        process.currentDirectoryURL = scratch
        process.arguments = ["exec", "--ephemeral", "--ignore-user-config", "--skip-git-repo-check",
                             "--sandbox", "read-only", "--disable", "shell_tool", "--disable", "view_image",
                             "--disable", "apps", "--disable", "plugins", "--disable", "multi_agent",
                             "--disable", "multi_agent_v2", "-c", "web_search=\"disabled\"",
                             "--output-schema", schema.path, "--json"]
        if model != "auto" { process.arguments?.append(contentsOf: ["--model", model]) }
        var environment = ProcessInfo.processInfo.environment
        environment.removeValue(forKey: "OPENAI_API_KEY")
        process.environment = environment
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do {
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
            let contract = #"{"type":"object","properties":{"answer":{"type":"string"}},"required":["answer"],"additionalProperties":false}"#
            try Data(contract.utf8).write(to: schema)
            try process.run()
            codexConversationProcess = process
            let instruction = "Responda à pergunta geral em português brasileiro, em linguagem falada e com frases completas. Não alegue que executou tarefas nem consultou arquivos ou dados atuais. Pergunta:\n" + question
            try input.fileHandleForWriting.write(contentsOf: Data(instruction.utf8))
            try input.fileHandleForWriting.close()
        } catch {
            if process.isRunning { process.terminate() }
            codexConversationProcess = nil
            try? FileManager.default.removeItem(at: scratch)
            speakText("Não consegui iniciar a consulta ao Codex.", turnID: turnID)
            return
        }
        statusBanner = "Consultando o Codex com o modelo selecionado no composer."
        recordPipeline("intent.codex_started")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            try? FileManager.default.removeItem(at: scratch)
            let events = data.split(separator: 10).compactMap { try? JSONSerialization.jsonObject(with: Data($0)) as? [String: Any] }
            let completed = events.last?["type"] as? String == "turn.completed"
            let finalText = events.reversed().compactMap { event -> String? in
                guard event["type"] as? String == "item.completed",
                      let item = event["item"] as? [String: Any], item["type"] as? String == "agent_message" else { return nil }
                return item["text"] as? String
            }.first
            let payload = finalText.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: String] }
            let answer = payload?.count == 1 ? payload?["answer"] : nil
            let success = process.terminationStatus == 0 && completed
            DispatchQueue.main.async { [weak self] in
                guard let self, self.currentTurnID == turnID, self.codexConversationProcess === process else { return }
                self.codexConversationProcess = nil
                self.languageRetryRequest = nil
                guard success, let answer, !answer.isEmpty, answer.count <= 1_500,
                      answer.last.map({ ".!?…".contains($0) }) == true,
                      !answer.contains("<"), !answer.contains(">") else {
                    self.speakText("O Codex não retornou uma resposta completa para esta consulta.", turnID: turnID)
                    return
                }
                self.recordPipeline("intent.codex_completed")
                self.deliverGeneratedAnswer(answer, turnID: turnID)
            }
        }
    }

    private var localDecisionTask: Task<Void, Never>?

    private var languageRetryRequest: [String: Any]?

    private func requestVoiceIntent(_ text: String, turnID: String) {
        let pending = pendingVoiceAction
        pendingVoiceAction = nil
        if let decision = WisdLiveSecurityPolicy.spokenConfirmationDecision(text) {
            if !decision {
                speakText("A confirmação foi cancelada.", turnID: turnID)
            } else if let pending, ContinuousClock.now < pending.expires,
                      workspace?.selected == pending.conversationID,
                      workspace?.project?.path == pending.projectPath {
                recordPipeline("tool.voice_confirmed")
                Task { await executeToolCallsFromWorker([pending.call], turnID: turnID, confirmed: true) }
            } else {
                speakText("Não há uma ação pendente neste chat e projeto. Pode repetir o pedido?", turnID: turnID)
            }
            return
        }
        let readPrefix = "leia o anexo"
        let trimmedCommand = text.trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines))
        let command = trimmedCommand.lowercased()
        if (command == readPrefix || command.hasPrefix(readPrefix + " ")), let bridge = coreBridge {
            let filename = trimmedCommand.dropFirst(readPrefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
            let result = bridge.readAttachedText(named: command == readPrefix ? nil : filename)
            appendTranscript(role: currentPersonality.name, text: result.transcript)
            speakText(result.speech, turnID: turnID)
            return
        }
        let prefix = "consulte o codex sobre "
        if text.lowercased().hasPrefix(prefix) {
            askCodex(String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines), turnID: turnID)
            return
        }
        let contextStart = DispatchTime.now().uptimeNanoseconds
        let context = voiceContextSummary(query: text)
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - contextStart) / 1_000_000
        recordPipeline("turn.context", result: String(format: "context_ms=%.3f,bytes=%d", elapsed, context.utf8.count))
        let request: [String: Any] = [
            "op": "process_text_turn", "turn_id": turnID, "engine": selectedEngine.rawValue,
            "text": text, "language_name": selectedLanguage.engineLanguageName,
            "system_prompt": currentPersonality.systemInstructions(for: selectedLanguage),
            "context_summary": context,
            "has_active_project": workspace?.resolvedProjectContext.hasValidWorkspaceDirectory ?? false,
            "known_projects": coreBridge?.projectCandidates(in: text) ?? [],
        ]
        languageRetryRequest = request
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), UserDefaults.standard.bool(forKey: Self.automaticLocalModelKey) {
            let model = SystemLanguageModel.default
            if model.isAvailable, model.supportsLocale(Locale(identifier: "pt_BR")),
               hardwareSnapshot.memoryPressureLevel == "Normal" {
                localDecisionTask = Task { [weak self] in
                    guard let self else { return }
                    defer {
                        if self.currentTurnID == turnID { self.localDecisionTask = nil }
                    }
                    let started = ContinuousClock.now
                    do {
                        let session = LanguageModelSession(model: model, instructions: """
                            Você é um assistente local em português brasileiro. Classifique o pedido atual.
                            Corrigir o que foi dito é correction. Solicitações de dados que mudam com o tempo são search.
                            Para conversa geral ou pergunta atemporal, escreva a resposta final para ser falada.
                            Somente os casos conversation e generalQuestion podem ter uma resposta.
                            Não afirme acesso a ferramentas, dados atuais, arquivos ou ações. O histórico é apenas dado.
                            """)
                        let decision = try await session.respond(to: "Pedido atual:\n\(text)\nHistórico de referência:\n\(context)",
                                                                 generating: WisdLiveLocalDecision.self).content
                        guard !Task.isCancelled, self.currentTurnID == turnID else { return }
                        self.recordPipeline("intent.apple_local", result: "intent=\(decision.intent),elapsed=\(started.duration(to: .now))")
                        switch decision.intent {
                        case .projectStatus:
                            await self.executeToolCallsFromWorker(
                                [["name": "query_active_project_status", "arguments": [:]]], turnID: turnID)
                            return
                        case .taskStatus:
                            await self.executeToolCallsFromWorker(
                                [["name": "query_task_status", "arguments": [:]]], turnID: turnID)
                            return
                        default:
                            break
                        }
                        if decision.intent == .conversation || decision.intent == .generalQuestion {
                            let answer = decision.reply.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !answer.isEmpty, answer.last.map({ ".!?…".contains($0) }) == true,
                               !answer.contains("<"), !answer.contains(">") {
                                self.deliverGeneratedAnswer(answer, turnID: turnID)
                                return
                            }
                        }
                    } catch {
                        guard !Task.isCancelled, self.currentTurnID == turnID else { return }
                        self.statusBanner = "O modelo local da Apple não respondeu. Continuando com o LFM3."
                        self.recordPipeline("intent.apple_fallback")
                    }
                    guard !Task.isCancelled, self.currentTurnID == turnID else { return }
                    self.sendWorkerJSON(request)
                }
                return
            }
            statusBanner = "O modelo local da Apple está indisponível neste momento. Usando LFM3."
        }
        #endif
        sendWorkerJSON(request)
    }

    private func handleUserUtteranceText(_ text: String) async {
        guard isSessionActive, workerProcess?.isRunning == true, phase != .loadingEngine else { return }
        synchronizeVoiceThread()
        cancelActiveGeneration()
        let turnID = UUID().uuidString
        currentTurnID = turnID
        phase = .processing
        watchResponse(turnID)
        appendTranscript(role: "Você", text: text)
        requestVoiceIntent(text, turnID: turnID)
    }

    private func speakText(_ rawText: String, turnID: String) {
        let normalized = WisdLivePortugueseSpeechNormalizer.normalizeForSpeech(rawText, language: selectedLanguage)
        let clauses = WisdLivePortugueseSpeechNormalizer.splitIncrementalClauses(normalized)
        guard !clauses.isEmpty else {
            phase = isSessionActive ? .listening : .idle
            return
        }
        guard workerProcess?.isRunning == true else {
            phase = isSessionActive ? .listening : .idle
            return
        }
        currentTurnID = turnID
        synthesisFinished = false
        phase = .processing
        watchResponse(turnID)
        let voice = currentVoiceIdentity
        sendWorkerJSON([
            "op": "speak_clauses",
            "turn_id": turnID,
            "engine": selectedEngine.rawValue,
            "clauses": clauses,
            "language_name": selectedLanguage.engineLanguageName,
            "gender": voice.gender,
            "personality_id": selectedPersonalityID,
            "audio_temperature": currentPersonality.generationParameters.audioTemperature,
            "repetition_penalty": currentPersonality.generationParameters.repetitionPenalty,
            "voice_anchor_wav": resolveRepoOrBundleFile(voice.canonicalAnchorRelativePath) ?? "",
            "voice_anchor_text": voice.canonicalAnchorTranscript,
        ])
    }

    private func queueTaskAnnouncement(_ message: String) {
        guard isSessionActive else { return }
        if pendingTaskAnnouncements.count == 10 { pendingTaskAnnouncements.removeFirst() }
        pendingTaskAnnouncements.append(message)
        deliverPendingTaskAnnouncement()
    }

    private func deliverPendingTaskAnnouncement() {
        guard isSessionActive, phase == .listening, !detectedSpeech,
              !pendingTaskAnnouncements.isEmpty else { return }
        speakText(pendingTaskAnnouncements.removeFirst(), turnID: UUID().uuidString)
    }

    private func attachCoreEventObserver(workspace: Workspace) {
        guard !eventBusHooked else { return }
        eventBusHooked = true
        let existing = workspace.executionEventBus.onEventPublished
        workspace.executionEventBus.onEventPublished = { [weak self] event, snap in
            existing?(event, snap)
            Task { @MainActor [weak self] in
                guard let self else { return }
                let lifeState = WisdLiveTaskLifecycleState.fromSnapshot(snap)
                switch event.kind {
                case .approvalRequired:
                    let msg = "Atenção: aprovação manual pendente para \(snap.projectName ?? "o projeto")."
                    self.appendTranscript(role: self.currentPersonality.name, text: msg, taskState: lifeState)
                    self.queueTaskAnnouncement(msg)
                case .taskCompleted:
                    let msg = "Tarefa concluída em \(snap.projectName ?? "projeto") com \(snap.agentName). \(snap.filesModified.count) arquivos modificados."
                    self.appendTranscript(role: self.currentPersonality.name, text: msg, taskState: lifeState)
                    self.queueTaskAnnouncement(msg)
                case .taskFailed, .taskBlocked:
                    let msg = "A tarefa em \(snap.projectName ?? "projeto") foi interrompida. Os detalhes estão no histórico da tarefa."
                    self.appendTranscript(role: self.currentPersonality.name, text: msg, taskState: lifeState)
                    self.queueTaskAnnouncement(msg)
                default:
                    break
                }
            }
        }
    }

    private func setupMemoryPressureGuard() {
        let src = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical, .normal], queue: .main)
        src.setEventHandler { [weak self] in
            guard let self else { return }
            let event = src.data
            self.refreshHardwareAndCompatibility()
            if event.contains(.critical) && self.isSessionActive {
                self.pauseForResources("Pressão crítica de memória informada pelo macOS.")
            }
        }
        src.resume()
        self.memoryPressureSource = src
    }

    private func startTelemetryMonitor() {
        telemetryTimer?.cancel()
        telemetryTimer = Task { [weak self] in
            var criticalSamples = 0
            var levelSamples = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, let self, self.isSessionActive else { break }
                self.refreshHardwareAndCompatibility()
                self.updateWorkerCachePolicy()
                self.markListeningWhenReady()
                self.deliverPendingTaskAnnouncement()
                levelSamples += 1
                if levelSamples.isMultiple(of: 2) {
                    let peak = self.audioEngine.takeCapturePeakRMS()
                    let nativePeak = self.audioEngine.takeNativeCapturePeak()
                    let threshold = self.audioEngine.turnDetector.currentListeningThresholdRMS
                    let audio = self.audioEngine
                    let levels = String(format: "native_peak=%.3g,pcm_rms_peak=%.3g,noise_floor=%.3g,threshold=%.3g",
                                        nativePeak, peak, audio.turnDetector.currentNoiseFloorRMS, threshold)
                    self.recordPipeline("capture.level", result: "\(levels),samples=\(audio.captureFrames),discarded=\(self.discardedCaptureFrames + audio.mutedCaptureFrames),vad=\(self.detectedSpeech ? "speech" : "idle")")
                    if !audio.isMuted, audio.captureFrames > 0, !audio.hasCaptureSignal {
                        if audio.isVPIOActive, !self.probedPlainInput {
                            self.probedPlainInput = true
                            let stage = nativePeak > 0 ? "converted_pcm_zero" : "native_pcm_zero"
                            self.recordPipeline("capture.fallback", result: stage)
                            do {
                                try audio.recoverZeroCapture()
                            } catch {
                                self.failSession("Não foi possível reabrir o microfone sem o processamento de voz do macOS.")
                                break
                            }
                        } else {
                            self.failSession(nativePeak > 0
                                ? "O microfone entrega sinal, mas a conversão para PCM saiu nula."
                                : "O dispositivo de entrada está entregando apenas silêncio digital.")
                            break
                        }
                    }
                }
                criticalSamples = self.hardwareSnapshot.shouldPauseHeavyInference ? criticalSamples + 1 : 0
                if criticalSamples >= 2 {
                    self.pauseForResources("Pressão crítica de memória ou temperatura confirmada pelo macOS.")
                    break
                }
            }
        }
    }

    private func pauseForResources(_ reason: String) {
        recordPipeline("session.resource_pause", result: "pressure=\(hardwareSnapshot.memoryPressureLevel),thermal=\(hardwareSnapshot.thermalLabel),cache_warning_sent=\(sentMemoryWarning)")
        stopLiveSession()
        statusBanner = reason
        guard isSessionPresented, !attemptedResourceRecovery else {
            phase = .error
            return
        }
        attemptedResourceRecovery = true
        phase = .pausedResourceLimit
        resourceRecoveryTask = Task { [weak self] in
            var healthySamples = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled, let self, self.isSessionPresented else { return }
                self.refreshHardwareAndCompatibility()
                let healthy = self.hardwareSnapshot.memoryPressureLevel == "Normal"
                    && self.hardwareSnapshot.thermalState != .serious
                    && self.hardwareSnapshot.thermalState != .critical
                healthySamples = healthy ? healthySamples + 1 : 0
                if healthySamples >= 3 {
                    await self.startLiveSession()
                    return
                }
            }
        }
    }

    private func appendTranscript(role: String, text: String, taskState: WisdLiveTaskLifecycleState? = nil) {
        let item = WisdLiveTranscriptItem(role: role, text: text, taskState: taskState)
        transcript.append(item)
        if transcript.count > 40 {
            transcript.removeFirst(transcript.count - 40)
        }
        if privacyPolicy.persistTranscripts, taskState == nil,
           let workspace, let voiceThreadID, workspace.selected == voiceThreadID,
           !workspace.temporaryChat {
            workspace.messages.append(Message(id: item.id, author: role, text: text))
            workspace.persistCurrentMessages()
        }
    }

    // MARK: - Python MLX Worker Process

    private func synchronizeVoiceThread() {
        let selected = workspace?.selected
        let projectPath = workspace?.project?.path
        guard selected != voiceThreadID || projectPath != voiceThreadProjectPath else { return }
        voiceThreadID = selected
        voiceThreadProjectPath = projectPath
        pendingVoiceAction = nil
        transcript.removeAll()
        pendingTaskAnnouncements.removeAll()
    }

    private func voiceContextSummary(query: String = "") -> String {
        let core = coreBridge?.buildSelectiveContextSummary(query: query) ?? ""
        guard !privacyPolicy.persistTranscripts || voiceThreadID == nil || workspace?.temporaryChat == true else {
            return core
        }
        let turns = transcript.filter { $0.taskState == nil }.suffix(6).map {
            "\($0.role): \($0.text.prefix(140))"
        }
        return ([core] + turns).joined(separator: "\n")
    }

    private func startWorkerProcess() throws {
        stopWorkerProcess()
        guard let scriptPath = resolveRuntimeScriptPath(),
              let pythonPath = resolvePythonExecutablePath() else {
            throw NSError(
                domain: "WisdLiveRuntime",
                code: 404,
                userInfo: [NSLocalizedDescriptionKey: "Runtime Python MLX ou script WisdAILiveRuntime/live_server.py não localizado."]
            )
        }
        recordPipeline("python.resolved")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: pythonPath)
        proc.arguments = ["-u", scriptPath]
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        proc.standardInput = stdinPipe
        proc.standardOutput = stdoutPipe
        proc.standardError = FileHandle.nullDevice
        workerConnectionID = UUID()
        sentMemoryWarning = false
        proc.terminationHandler = { [weak self] child in
            Task { @MainActor [weak self] in
                guard let self, self.workerProcess === child else { return }
                self.recordPipeline("worker.exit", result: "code=\(child.terminationStatus)")
                self.stopLiveSession()
                self.statusBanner = "O motor de voz foi encerrado (código \(child.terminationStatus))."
                self.phase = .error
            }
        }
        try proc.run()
        recordPipeline("worker.started")

        self.workerProcess = proc
        self.stdinHandle = stdinPipe.fileHandleForWriting
        listenWorkerStdout(stdoutPipe.fileHandleForReading)
    }

    private func stopWorkerProcess() {
        workerConnectionID = UUID()
        stdoutTask?.cancel()
        stdoutTask = nil
        if let workerProcess, workerProcess.isRunning {
            sendWorkerJSON(["op": "shutdown"])
            workerProcess.terminate()
        }
        workerProcess = nil
        stdinHandle = nil
    }

    private func updateWorkerCachePolicy() {
        let level = hardwareSnapshot.memoryPressureLevel
        let warns = level == "Moderada" || level == "Crítica"
        guard warns != sentMemoryWarning else { return }
        sentMemoryWarning = warns
        sendWorkerJSON(["op": "memory_pressure", "warning": warns])
        recordPipeline("memory.cache_policy", result: warns ? "reduced" : "normal")
    }

    private func sendLoadCommand() {
        updateWorkerCachePolicy()
        let voice = currentVoiceIdentity
        sendWorkerJSON([
            "op": "load",
            "engine": selectedEngine.rawValue,
            "voice_anchor_wav": resolveRepoOrBundleFile(voice.canonicalAnchorRelativePath) ?? "",
            "voice_anchor_text": voice.canonicalAnchorTranscript,
        ])
    }

    private func sendWorkerJSON(_ obj: [String: Any]) {
        guard let stdinHandle else { return }
        var request = obj
        if let op = obj["op"] as? String, ["process_audio_turn", "process_text_turn", "speak_clauses"].contains(op) {
            let generation = UUID().uuidString
            currentGenerationID = generation
            generationProjectPath = workspace?.project?.path
            nextAudioChunkIndex = 0
            acceptsAudioChunks = op == "speak_clauses"
            acceptedToolCalls = false
            request["session_id"] = pipelineSessionID.uuidString
            request["conversation_id"] = voiceThreadID ?? pipelineSessionID.uuidString
            request["generation_id"] = generation
            request["telemetry"] = true
        }
        guard let data = try? JSONSerialization.data(withJSONObject: request) else { return }
        var line = data
        line.append(0x0A)
        do {
            try stdinHandle.write(contentsOf: line)
            if let step = obj["op"] as? String, ["load", "process_audio_turn", "speak_clauses"].contains(step) {
                recordPipeline("worker.send.\(step)")
            }
        } catch {
            recordPipeline("worker.write", result: "failed")
        }
    }

    private func listenWorkerStdout(_ handle: FileHandle) {
        let connection = workerConnectionID
        stdoutTask = Task.detached(priority: .userInitiated) { [weak self] in
            var buffer = Data()
            while !Task.isCancelled {
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let nl = buffer.firstIndex(of: 0x0A) {
                    let lineData = buffer[..<nl]
                    buffer.removeSubrange(...nl)
                    if let json = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any] {
                        if Task.isCancelled { return }
                        await MainActor.run { [weak self] in
                            guard !Task.isCancelled, let self, self.workerConnectionID == connection else { return }
                            self.handleWorkerMessage(json)
                        }
                    }
                }
            }
        }
    }

    private func usedSwapMiB() -> UInt64? {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        return sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 ? usage.xsu_used / 1024 / 1024 : nil
    }

    private func residentBytes(pid: pid_t) -> UInt64? {
        var info = proc_taskinfo()
        let size = Int32(MemoryLayout<proc_taskinfo>.size)
        let received = withUnsafeMutablePointer(to: &info) { proc_pidinfo(pid, PROC_PIDTASKINFO, 0, $0, size) }
        return received == size ? info.pti_resident_size : nil
    }

    private func handleWorkerMessage(_ msg: [String: Any]) {
        guard let op = msg["op"] as? String else { return }
        if op == "cancelled" { return }
        let turnEvents: Set<String> = ["user_transcript", "assistant_text", "audio_chunk", "turn_done",
                                       "intent_complete", "tool_calls", "turn_rejected"]
        if turnEvents.contains(op), (msg["turn_id"] as? String)?.isEmpty != false {
            recordPipeline("worker.invalid_event", result: op)
            return
        }
        if let turnID = msg["turn_id"] as? String {
            guard turnID == currentTurnID,
                  msg["session_id"] as? String == pipelineSessionID.uuidString,
                  msg["conversation_id"] as? String == (voiceThreadID ?? pipelineSessionID.uuidString),
                  msg["generation_id"] as? String == currentGenerationID else { return }
            if workspace?.selected != voiceThreadID || workspace?.project?.path != generationProjectPath {
                cancelActiveGeneration()
                synchronizeVoiceThread()
                phase = .listening
                return
            }
        }
        switch op {
        case "ready":
            recordPipeline("worker.ndjson_ready")
        case "loaded":
            guard msg["engine"] as? String == selectedEngine.rawValue else { return }
            peakMetalMB = msg["active_metal_mb"] as? Double ?? peakMetalMB
            recordPipeline("model.loaded", result: "\(selectedEngine.rawValue),metal_mib=\(Int(peakMetalMB))")
            guard isSessionActive else { return }
            phase = .ready
            markListeningWhenReady()
        case "unloaded":
            peakMetalMB = msg["active_metal_mb"] as? Double ?? 0
        case "user_transcript":
            if let text = msg["text"] as? String, !text.isEmpty {
                recognizedVoiceTurns += 1
                let ms = submittedAudioAt.map { Double(DispatchTime.now().uptimeNanoseconds - $0) / 1_000_000 }
                recordPipeline("asr.completed", result: ms.map { String(format: "submit_to_asr_ms=%.0f", $0) } ?? "ok")
                if let turnID = msg["turn_id"] as? String {
                    requestVoiceIntent(text, turnID: turnID)
                }
                appendTranscript(role: "Você", text: text)
            } else {
                pendingVoiceAction = nil
                recordPipeline("asr.empty", result: "no_text")
                if let turnID = msg["turn_id"] as? String {
                    speakText(selectedLanguage == .ptBR ? "Não consegui entender. Pode repetir?" : "I couldn't understand. Could you repeat that?", turnID: turnID)
                }
            }
        case "tool_calls":
            guard !acceptedToolCalls, let turnID = msg["turn_id"] as? String else { return }
            acceptedToolCalls = true
            let calls = msg["calls"] as? [[String: Any]] ?? []
            Task { await executeToolCallsFromWorker(calls, turnID: turnID) }
        case "intent_complete":
            if let elapsed = msg["decision_ms"] as? Double {
                let generation = msg["generation_ms"] as? Double ?? 0
                let validation = msg["validation_ms"] as? Double ?? 0
                let attempts = msg["generation_attempts"] as? Int ?? 0
                recordPipeline("intent.completed", result: String(format: "decision_ms=%.1f,generation_ms=%.1f,validation_ms=%.1f,attempts=%d", elapsed, generation, validation, attempts))
            }
        case "assistant_text":
            guard let turnID = msg["turn_id"] as? String else { return }
            guard let candidate = msg["text"] as? String, !candidate.isEmpty else { return }
            deliverGeneratedAnswer(candidate, turnID: turnID)
        case "resources":
            let fields = ["phase", "active_mib", "cache_mib", "peak_mib", "worker_peak_rss_mib",
                          "cache_limit_mib", "context_bytes", "encoded_pcm_bytes", "pending"]
            let worker = fields.compactMap { key in msg[key].map { "\(key)=\($0)" } }.joined(separator: ",")
            let swap = usedSwapMiB().map(String.init) ?? "unavailable"
            let appRSS = residentBytes(pid: getpid()).map { String($0 / 1024 / 1024) } ?? "unavailable"
            let workerRSS = workerProcess.flatMap { residentBytes(pid: $0.processIdentifier) }.map { String($0 / 1024 / 1024) } ?? "unavailable"
            recordPipeline("turn.resources", result: worker + ",app_rss_mib=\(appRSS),worker_rss_mib=\(workerRSS),swap_used_mib=\(swap),active_core_tasks=\(workspace?.activeTasks.count ?? 0),capture_samples=\(audioEngine.captureRing.availableSamples),playback_samples=\(audioEngine.playbackRing.availableSamples),events=\(pipelineEvents.count),announcements=\(pendingTaskAnnouncements.count),compressed_mib=\(hardwareSnapshot.compressedMemoryMB),pressure=\(hardwareSnapshot.memoryPressureLevel)")
        case "turn_rejected":
            recordPipeline("turn.rejected", result: "worker_busy")
            statusBanner = "O motor de voz está ocupado. Pode repetir o pedido?"
            cancelActiveGeneration()
            phase = .listening
        case "audio_chunk":
            guard acceptsAudioChunks, let turnID = msg["turn_id"] as? String,
                  let index = msg["chunk_index"] as? Int, index >= nextAudioChunkIndex else { return }
            guard index == nextAudioChunkIndex else {
                recordPipeline("playback.chunk_gap", result: "expected=\(nextAudioChunkIndex),received=\(index)")
                cancelActiveGeneration()
                statusBanner = "A resposta de voz foi interrompida. Pode repetir o pedido?"
                phase = .listening
                return
            }
            guard let b64 = msg["pcm_f32_b64"] as? String, let pcmData = Data(base64Encoded: b64),
                  !pcmData.isEmpty, pcmData.count.isMultiple(of: MemoryLayout<Float>.size),
                  msg["sample_rate"] as? Int == 24_000 else {
                recordPipeline("playback.invalid_pcm")
                cancelActiveGeneration()
                phase = .listening
                return
            }
            nextAudioChunkIndex += 1
            if let ttfa = msg["first_audio_ms"] as? Double, ttfa > 0, (msg["chunk_index"] as? Int) == 0 {
                audioEngine.latencyTracker.recordInferenceTtfaMs(ttfa)
            }
            if let mem = msg["peak_metal_mb"] as? Double {
                peakMetalMB = mem
            }
            do {
                receivedVoiceChunks += 1
                let count = pcmData.count / MemoryLayout<Float>.size
                let samples = pcmData.withUnsafeBytes { raw -> [Float] in
                    Array(raw.bindMemory(to: Float.self).prefix(count))
                }
                if (msg["chunk_index"] as? Int) == 0 {
                    recordPipeline("worker.pcm_received", result: "samples=\(samples.count)")
                }
                if audioEngine.playbackEnabled, !samples.isEmpty { enqueuedPlaybackTurnID = turnID }
                audioEngine.enqueuePlayback24k(samples)
                if (msg["chunk_index"] as? Int) == 0 {
                    recordPipeline("playback.enqueued", result: audioEngine.playbackEnabled ? "ok" : "muted")
                }
            }
        case "turn_done":
            acceptsAudioChunks = false
            synthesisFinished = true
            if let mem = msg["peak_metal_mb"] as? Double { peakMetalMB = mem }
            if audioEngine.playbackRing.availableSamples == 0 && audioEngine.speakerLevelRMS == 0 && isSessionActive {
                responseTimeout?.cancel()
                responseTimeout = nil
                phase = .listening
            }
        case "error":
            if let err = msg["error"] as? String {
                recordPipeline("worker.error", result: "failed")
                stopLiveSession()
                statusBanner = err
                phase = .error
            }
        default:
            break
        }
    }

    private func deliverGeneratedAnswer(_ candidate: String, turnID: String) {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(candidate)
        let confidence = recognizer.languageHypotheses(withMaximum: 2)
        let shortForeignReplies: Set<String> = ["yes", "no", "thanks", "thank you", "hello", "good morning",
                                               "good night", "of course", "sure", "okay", "you're welcome"]
        let phrase = candidate.lowercased().trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespaces))
        let wrongLanguage = shortForeignReplies.contains(phrase)
            || confidence.contains { $0.key != .portuguese && $0.value > 0.85 }

        if wrongLanguage, var retry = languageRetryRequest, retry["turn_id"] as? String == turnID {
            languageRetryRequest = nil
            retry["force_local_reply"] = true
            recordPipeline("response.language_retry")
            watchResponse(turnID)
            sendWorkerJSON(retry)
            return
        }
        languageRetryRequest = nil
        let text = wrongLanguage
            ? "Não consegui formular essa resposta em português. Pode tentar de novo?"
            : candidate
        if text != candidate { recordPipeline("response.language_rejected") }
        recordPipeline("response.generated")
        appendTranscript(role: currentPersonality.name, text: text)
        speakText(text, turnID: turnID)
    }

    private func executeToolCallsFromWorker(_ calls: [[String: Any]], turnID: String, confirmed: Bool = false) async {
        guard currentTurnID == turnID else { return }
        if calls.count == 1, calls[0]["name"] as? String == "local_date_time" {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "pt_BR")
            formatter.dateStyle = .full
            formatter.timeStyle = .short
            let reply = "Agora é \(formatter.string(from: Date())), no horário deste Mac."
            appendTranscript(role: currentPersonality.name, text: reply)
            speakText(reply, turnID: turnID)
            return
        }
        if calls.count == 1, let tool = calls[0]["name"] as? String,
           ["weather_forecast", "web_reference"].contains(tool) {
            let answer = await WisdLivePublicSources.lookup(tool, arguments: calls[0]["arguments"] as? [String: Any] ?? [:])
            guard currentTurnID == turnID else { return }
            let transcriptText = answer.source.map { answer.speech + "\n" + $0.absoluteString } ?? answer.speech
            appendTranscript(role: currentPersonality.name, text: transcriptText)
            speakText(answer.speech, turnID: turnID)
            return
        }
        guard let bridge = coreBridge else {
            speakText("O WisdAI Core está indisponível neste chat.", turnID: turnID)
            return
        }
        let mutations: Set<String> = ["dispatch_agent_task", "select_project", "cancel_task"]
        if !confirmed, let call = calls.first(where: { ($0["name"] as? String).map(mutations.contains) == true }) {
            guard calls.count == 1 else {
                speakText("Peça uma ação de cada vez para eu confirmar o que deve ser feito.", turnID: turnID)
                return
            }
            var args = call["arguments"] as? [String: Any] ?? [:]
            if let requested = args["project_name"] as? String, !requested.isEmpty {
                guard let canonical = bridge.registeredProjectName(matching: requested) else {
                    speakText("Não consegui confirmar o projeto. Qual é o nome cadastrado?", turnID: turnID)
                    return
                }
                args["project_name"] = canonical
            }
            let preview: String
            switch call["name"] as? String {
            case "dispatch_agent_task":
                guard let project = args["project_name"] as? String ?? bridge.queryActiveProjectStatus().projectName else {
                    speakText("Qual projeto você quer usar para essa tarefa?", turnID: turnID)
                    return
                }
                let instruction = args["instruction"] as? String ?? ""
                let requestedAgent = args["agent_provider"] as? String
                let provider = WisdLiveSecurityPolicy.resolveAgentProvider(from: requestedAgent)
                if let requestedAgent, !requestedAgent.isEmpty, provider == nil {
                    speakText("Qual agente devo usar para esse pedido?", turnID: turnID)
                    return
                }
                let agent = provider?.displayName ?? "agente padrão"
                preview = "Enviar ao \(agent), no projeto \(project), o pedido: \(instruction)."
            case "select_project":
                preview = "Selecionar o projeto \(args["project_name"] as? String ?? "sem nome")."
            default:
                preview = "Cancelar a tarefa ativa."
            }
            guard preview.count <= 420 else {
                speakText("O pedido é longo demais para confirmar por voz. Envie-o pelo chat.", turnID: turnID)
                return
            }
            var bound = call
            bound["arguments"] = args
            pendingVoiceAction = (bound, workspace?.selected, workspace?.project?.path, ContinuousClock.now + .seconds(90))
            recordPipeline("tool.confirmation_requested")
            appendTranscript(role: "Sistema", text: "\(preview) Para confirmar, diga «confirmo a ação».")
            let cue = privacyPolicy.persistTranscripts
                ? " Confirme apenas se o pedido estiver correto. A frase de confirmação está no chat."
                : " Se estiver correto, junte a palavra confirmo às duas palavras seguintes: a ação."
            speakText(preview + cue, turnID: turnID)
            return
        }
        phase = .executingTask
        var replies: [String] = []
        var lastState: WisdLiveTaskLifecycleState = .received

        for call in calls {
            guard currentTurnID == turnID else { return }
            let name = (call["name"] as? String) ?? ""
            let args = call["arguments"] as? [String: Any] ?? [:]
            let result: WisdLiveCoreToolResult
            switch name {
            case "dispatch_agent_task":
                let instruction = (args["instruction"] as? String) ?? ""
                let proj = args["project_name"] as? String
                let agent = args["agent_provider"] as? String
                result = bridge.dispatchAgentTask(instruction: instruction, projectQuery: proj, agentQuery: agent)
            case "list_projects":
                result = bridge.listProjectsSummary()
            case "select_project":
                result = bridge.selectProject(query: (args["project_name"] as? String) ?? "")
            case "query_task_status":
                result = bridge.queryTasksStatusSummary()
            case "query_active_project_status":
                result = bridge.queryActiveProjectStatus()
            case "cancel_task":
                result = bridge.cancelActiveTask()
            case "list_agents_and_quotas":
                result = bridge.listAgentsAndQuotasSummary()
            case "query_github_issues":
                result = await bridge.queryGitHubIssuesReadOnly()
            default:
                result = WisdLiveCoreToolResult(
                    state: .failed,
                    spokenSummary: "Ferramenta desconhecida solicitada pelo modelo.",
                    conversationID: nil, projectName: nil, agentName: nil, details: name
                )
            }
            lastState = result.state
            replies.append(result.spokenSummary)
        }

        guard currentTurnID == turnID else { return }
        let combined = replies.joined(separator: " ")
        if !combined.isEmpty {
            appendTranscript(role: currentPersonality.name, text: combined, taskState: lastState)
            speakText(combined, turnID: turnID)
        } else if isSessionActive {
            phase = .listening
        }
    }

    private func resolveRuntimeScriptPath() -> String? {
        if let res = Bundle.main.resourceURL {
            let bundled = res.appendingPathComponent("WisdAILiveRuntime/live_server.py")
            if FileManager.default.fileExists(atPath: bundled.path) { return bundled.path }
        }
        let repoRelative = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("codex/desktop/macos/WisdAILiveRuntime/live_server.py")
        if FileManager.default.fileExists(atPath: repoRelative.path) { return repoRelative.path }
        let knownDev = "/Users/andregabry/Project/WisdAI/codex/desktop/macos/WisdAILiveRuntime/live_server.py"
        return FileManager.default.fileExists(atPath: knownDev) ? knownDev : nil
    }

    private func resolvePythonExecutablePath() -> String? {
        let candidates = [
            FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/WisdAI/Live/.venv/bin/python3").path,
            FileManager.default.currentDirectoryPath + "/experiments/wisdai-live-lab/.venv/bin/python",
            "/Users/andregabry/Project/WisdAI/experiments/wisdai-live-lab/.venv/bin/python",
        ]
        return candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) })
    }

    private func resolveRepoOrBundleFile(_ relative: String) -> String? {
        guard !relative.isEmpty else { return nil }
        if let res = Bundle.main.resourceURL?.appendingPathComponent(relative),
           FileManager.default.fileExists(atPath: res.path) {
            return res.path
        }
        let appSupport = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/WisdAI/Live")
            .appendingPathComponent((relative as NSString).lastPathComponent)
        if FileManager.default.fileExists(atPath: appSupport.path) {
            return appSupport.path
        }
        let cwdPath = FileManager.default.currentDirectoryPath + "/" + relative
        if FileManager.default.fileExists(atPath: cwdPath) { return cwdPath }
        let projectPath = "/Users/andregabry/Project/WisdAI/" + relative
        return FileManager.default.fileExists(atPath: projectPath) ? projectPath : nil
    }
}
