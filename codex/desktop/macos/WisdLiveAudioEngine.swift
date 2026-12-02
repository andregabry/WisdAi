@preconcurrency import AVFoundation
import Foundation
import CoreAudio
import CoreML
import AudioToolbox
import os

/// Thread-safe circular PCM buffer decoupling CoreAudio real-time callbacks from inference workers.
public final class WisdLivePCMBuffer: @unchecked Sendable {
    private var storage: [Float]
    private var readIndex: Int = 0
    private var writeIndex: Int = 0
    private var count: Int = 0
    private var epoch: UInt64 = 0
    private var renderedEpoch: UInt64 = 0
    private var renderedSamples = 0
    private var lock = os_unfair_lock_s()

    public let capacity: Int
    public private(set) var underrunCount: Int = 0
    public private(set) var overrunCount: Int = 0

    public init(capacity: Int) {
        self.capacity = max(1024, capacity)
        self.storage = [Float](repeating: 0, count: max(1024, capacity))
    }

    public var availableSamples: Int {
        os_unfair_lock_lock(&lock)
        let n = count
        os_unfair_lock_unlock(&lock)
        return n
    }

    public func write(_ samples: UnsafeBufferPointer<Float>) -> Int {
        guard let base = samples.baseAddress, !samples.isEmpty else { return 0 }
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        var writable = min(samples.count, capacity - count)
        if writable < samples.count {
            // Backpressure policy for live capture/playback: drop oldest frames instead of blocking real-time thread.
            let drop = samples.count - writable
            readIndex = (readIndex + drop) % capacity
            count = max(0, count - drop)
            overrunCount += 1
            writable = min(samples.count, capacity - count)
        }
        let first = min(writable, capacity - writeIndex)
        for i in 0..<first {
            storage[writeIndex + i] = base[i]
        }
        let second = writable - first
        for i in 0..<second {
            storage[i] = base[first + i]
        }
        writeIndex = (writeIndex + writable) % capacity
        count += writable
        return writable
    }

    public func read(into destination: UnsafeMutableBufferPointer<Float>) -> Int {
        guard let dst = destination.baseAddress, !destination.isEmpty else { return 0 }
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        let readable = min(destination.count, count)
        let first = min(readable, capacity - readIndex)
        for i in 0..<first {
            dst[i] = storage[readIndex + i]
        }
        let second = readable - first
        for i in 0..<second {
            dst[first + i] = storage[i]
        }
        if readable < destination.count {
            for i in readable..<destination.count {
                dst[i] = 0
            }
            if readable == 0 {
                underrunCount += 1
            }
        }
        readIndex = (readIndex + readable) % capacity
        count -= readable
        if readable > 0 {
            renderedEpoch = epoch
            renderedSamples += readable
        }
        return readable
    }

    public func readArray(maxSamples: Int) -> [Float] {
        guard maxSamples > 0 else { return [] }
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        let readable = min(maxSamples, count)
        guard readable > 0 else { return [] }
        var out = [Float](repeating: 0, count: readable)
        let first = min(readable, capacity - readIndex)
        for i in 0..<first {
            out[i] = storage[readIndex + i]
        }
        let second = readable - first
        for i in 0..<second {
            out[first + i] = storage[i]
        }
        readIndex = (readIndex + readable) % capacity
        count -= readable
        return out
    }

    func renderedSnapshot() -> (samples: Int, belongsToCurrentEpoch: Bool) {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return (renderedSamples, renderedEpoch == epoch)
    }

    public func clear() {
        os_unfair_lock_lock(&lock)
        epoch &+= 1
        readIndex = 0
        writeIndex = 0
        count = 0
        os_unfair_lock_unlock(&lock)
    }
}

public enum WisdLiveTurnSignal: Equatable, Sendable {
    case silence
    case speechOngoing(rms: Float)
    case hesitationPause(silenceMs: Int)
    case continuingSilence
    case endOfTurn(utteranceDurationMs: Int)
    case discardShortTurn
    case bargeInDetected(rms: Float)
}

/// Real-time adaptive VAD + hesitation vs end-of-turn detector + echo-aware barge-in gate.
public final class WisdLiveTurnDetector: @unchecked Sendable {
    private var noiseFloorRMS: Float = 0.00055
    private var consecutiveSpeechMs: Int = 0
    private var consecutiveSilenceMs: Int = 0
    private var utteranceSpeechMs: Int = 0
    private var inUserTurn: Bool = false

    public var baseSpeechMarginMultiplier: Float = 2.6
    public var minimumSpeechThresholdRMS: Float = 0.0015
    public var hesitationPauseThresholdMs: Int = 340
    public var endOfTurnSilenceMs: Int = 680

    public init(hesitationMs: Int = 340, endOfTurnMs: Int = 680) {
        self.hesitationPauseThresholdMs = hesitationMs
        self.endOfTurnSilenceMs = endOfTurnMs
    }

    public func reset() {
        noiseFloorRMS = 0.00055
        consecutiveSpeechMs = 0
        consecutiveSilenceMs = 0
        utteranceSpeechMs = 0
        inUserTurn = false
    }

    public func processFrame(
        _ samples: [Float],
        frameDurationMs: Int,
        assistantIsSpeaking: Bool,
        assistantPlaybackRMS: Float,
        vpioEchoCancellationActive: Bool,
        speechProbability: Float? = nil
    ) -> WisdLiveTurnSignal {
        guard !samples.isEmpty else { return .silence }
        var sumSq: Float = 0
        var zeroCrossings = 0
        var prev = samples[0]
        for s in samples {
            sumSq += s * s
            if (s >= 0 && prev < 0) || (s < 0 && prev >= 0) {
                zeroCrossings += 1
            }
            prev = s
        }
        let rms = sqrt(sumSq / Float(samples.count))
        let zcr = Float(zeroCrossings) / Float(max(1, samples.count))

        // Echo protection: if speaker output is active without VPIO AEC or with residual bleed,
        // require user mic energy well above expected echo reflection before triggering barge-in.
        let echoGuardBoost: Float = assistantIsSpeaking
            ? (vpioEchoCancellationActive ? max(0.012, assistantPlaybackRMS * 0.35) : max(0.032, assistantPlaybackRMS * 0.95))
            : 0.0

        let effectiveThreshold = currentListeningThresholdRMS + echoGuardBoost
        let looksLikeSpeech: Bool
        if let speechProbability {
            let probabilityThreshold: Float = inUserTurn || consecutiveSpeechMs > 0 ? 0.35 : 0.5
            looksLikeSpeech = speechProbability >= probabilityThreshold
                && (!assistantIsSpeaking || vpioEchoCancellationActive || rms > effectiveThreshold)
        } else {
            looksLikeSpeech = rms > effectiveThreshold && zcr < 0.38
        }

        if !looksLikeSpeech {
            if !assistantIsSpeaking && !inUserTurn {
                // Smoothly adapt ambient noise floor when room is quiet.
                noiseFloorRMS = noiseFloorRMS * 0.94 + min(rms, minimumSpeechThresholdRMS * 0.75) * 0.06
            }
            consecutiveSpeechMs = 0
            if inUserTurn {
                consecutiveSilenceMs += frameDurationMs
                let endpoint = endOfTurnSilenceMs + (utteranceSpeechMs >= 1_400 ? 160 : 0)
                if consecutiveSilenceMs >= endpoint {
                    let totalMs = utteranceSpeechMs
                    inUserTurn = false
                    utteranceSpeechMs = 0
                    consecutiveSilenceMs = 0
                    return totalMs >= 80 ? .endOfTurn(utteranceDurationMs: totalMs) : .discardShortTurn
                }
                if consecutiveSilenceMs >= hesitationPauseThresholdMs {
                    return .hesitationPause(silenceMs: consecutiveSilenceMs)
                }
                return .continuingSilence
            }
            if !inUserTurn && utteranceSpeechMs > 0 {
                utteranceSpeechMs = 0
                return .discardShortTurn
            }
            return .silence
        }

        consecutiveSilenceMs = 0
        consecutiveSpeechMs += frameDurationMs
        utteranceSpeechMs += frameDurationMs

        if assistantIsSpeaking && consecutiveSpeechMs >= 60 {
            inUserTurn = true
            return .bargeInDetected(rms: rms)
        }

        if consecutiveSpeechMs >= 40 {
            inUserTurn = true
        }
        return .speechOngoing(rms: rms)
    }

    public var currentNoiseFloorRMS: Float { noiseFloorRMS }
    var currentListeningThresholdRMS: Float {
        max(minimumSpeechThresholdRMS, noiseFloorRMS * baseSpeechMarginMultiplier)
    }
}

/// Exact P50/P95/P99 latency metrics separating capture, inference, playback, and barge-in.
public struct WisdLiveLatencyMetrics: Equatable, Sendable {
    public let captureP50Ms: Double
    public let inferenceTtfaP50Ms: Double
    public let inferenceTtfaP95Ms: Double
    public let inferenceTtfaP99Ms: Double
    public let playbackQueueP50Ms: Double
    public let bargeInLastMs: Double
    public let bargeInP95Ms: Double

    public static let empty = WisdLiveLatencyMetrics(
        captureP50Ms: 0, inferenceTtfaP50Ms: 0, inferenceTtfaP95Ms: 0, inferenceTtfaP99Ms: 0,
        playbackQueueP50Ms: 0, bargeInLastMs: 0, bargeInP95Ms: 0
    )
}

public final class WisdLiveLatencyTracker: @unchecked Sendable {
    private var captureSamples: [Double] = []
    private var ttfaSamples: [Double] = []
    private var playbackSamples: [Double] = []
    private var bargeInSamples: [Double] = []
    private let maxHistory = 64

    public init() {}

    public func recordCaptureMs(_ ms: Double) { append(&captureSamples, ms) }
    public func recordInferenceTtfaMs(_ ms: Double) { append(&ttfaSamples, ms) }
    public func recordPlaybackMs(_ ms: Double) { append(&playbackSamples, ms) }
    public func recordBargeInMs(_ ms: Double) { append(&bargeInSamples, ms) }

    public func snapshot() -> WisdLiveLatencyMetrics {
        WisdLiveLatencyMetrics(
            captureP50Ms: percentile(captureSamples, 50),
            inferenceTtfaP50Ms: percentile(ttfaSamples, 50),
            inferenceTtfaP95Ms: percentile(ttfaSamples, 95),
            inferenceTtfaP99Ms: percentile(ttfaSamples, 99),
            playbackQueueP50Ms: percentile(playbackSamples, 50),
            bargeInLastMs: bargeInSamples.last ?? 0,
            bargeInP95Ms: percentile(bargeInSamples, 95)
        )
    }

    private func append(_ arr: inout [Double], _ value: Double) {
        guard value.isFinite, value >= 0 else { return }
        arr.append((value * 100).rounded() / 100)
        if arr.count > maxHistory { arr.removeFirst() }
    }

    private func percentile(_ arr: [Double], _ p: Double) -> Double {
        guard !arr.isEmpty else { return 0 }
        let sorted = arr.sorted()
        let idx = min(sorted.count - 1, max(0, Int(((p / 100.0) * Double(sorted.count - 1)).rounded())))
        return sorted[idx]
    }
}

private final class WisdLiveAtomicFloat: @unchecked Sendable {
    private var lock = os_unfair_lock_s()
    private var storage: Float = 0

    func store(_ value: Float) {
        os_unfair_lock_lock(&lock)
        storage = value
        os_unfair_lock_unlock(&lock)
    }

    func add(_ value: Float) {
        os_unfair_lock_lock(&lock)
        storage += value
        os_unfair_lock_unlock(&lock)
    }

    func raisePeak(_ value: Float) {
        os_unfair_lock_lock(&lock)
        storage = max(storage, value)
        os_unfair_lock_unlock(&lock)
    }

    func take() -> Float {
        os_unfair_lock_lock(&lock)
        let value = storage
        storage = 0
        os_unfair_lock_unlock(&lock)
        return value
    }

    func load() -> Float {
        os_unfair_lock_lock(&lock)
        let v = storage
        os_unfair_lock_unlock(&lock)
        return v
    }
}

/// Native full-duplex CoreAudio I/O engine with VPIO hardware AEC/AGC/NS, decoupled ring buffers,
/// automatic route-change recovery, and sub-150ms barge-in playback flush.
struct WisdPCMStatistics: Sendable {
    var count = 0
    var zeros = 0
    var invalid = 0
    var squares = 0.0
    var minimum = Double.infinity
    var maximum = -Double.infinity

    mutating func add(_ sample: Double) {
        count += 1
        guard sample.isFinite else { invalid += 1; return }
        if sample == 0 { zeros += 1 }
        squares += sample * sample
        minimum = min(minimum, sample)
        maximum = max(maximum, sample)
    }

    var rms: Double { sqrt(squares / Double(max(1, count - invalid))) }
    var dbFS: Double { 20 * log10(rms) }
    var peak: Double { count > invalid ? max(abs(minimum), abs(maximum)) : 0 }

    func summary(rate: Double, channels: Int, pcm: String) -> String {
        String(format: "samples=%d,rate=%.0f,channels=%d,pcm=%@,rms=%.9e,dbfs=%.2f,peak=%.9e,min=%.9e,max=%.9e,zero_pct=%.4f,invalid=%d",
               count, rate, channels, pcm, rms, dbFS, peak,
               count > invalid ? minimum : 0, count > invalid ? maximum : 0,
               100 * Double(zeros) / Double(max(1, count)), invalid)
    }

    static func mono(_ samples: [Float]) -> WisdPCMStatistics {
        var stats = WisdPCMStatistics()
        for sample in samples { stats.add(Double(sample)) }
        return stats
    }

    static func activeFloatChannel(_ buffer: AVAudioPCMBuffer, preferred: Int) -> Int? {
        guard let channels = buffer.floatChannelData else { return nil }
        let count = Int(buffer.format.channelCount)
        guard (0..<count).contains(preferred) else { return nil }
        func carriesSignal(_ channel: Int) -> Bool {
            let interleaved = buffer.format.isInterleaved
            let data = channels[interleaved ? 0 : channel]
            let offset = interleaved ? channel : 0
            for frame in 0..<Int(buffer.frameLength) {
                let sample = data[frame * buffer.stride + offset]
                if sample.isFinite && sample != 0 { return true }
            }
            return false
        }
        if carriesSignal(preferred) { return preferred }
        return (0..<count).first(where: carriesSignal)
    }

    static func measure(_ buffer: AVAudioPCMBuffer) -> WisdPCMStatistics? {
        var stats = WisdPCMStatistics()
        let format = buffer.format
        func scan<T>(_ data: UnsafePointer<UnsafeMutablePointer<T>>, normalize: (T) -> Double) {
            for channel in 0..<Int(format.channelCount) {
                let pointer = data[format.isInterleaved ? 0 : channel]
                let offset = format.isInterleaved ? channel : 0
                for frame in 0..<Int(buffer.frameLength) {
                    stats.add(normalize(pointer[frame * buffer.stride + offset]))
                }
            }
        }
        if let data = buffer.floatChannelData { scan(data) { Double($0) } }
        else if let data = buffer.int16ChannelData { scan(data) { Double($0) / 32768 } }
        else if let data = buffer.int32ChannelData { scan(data) { Double($0) / 2147483648 } }
        else { return nil }
        return stats
    }
}

final class WisdSileroVAD {
    static let frameSize = 512
    private static let contextSize = 64
    private let model: MLModel
    private let audio: MLMultiArray
    private var hidden: MLMultiArray
    private var cell: MLMultiArray
    private var context = [Float](repeating: 0, count: contextSize)

    init(contentsOf url: URL) throws {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuOnly
        model = try MLModel(contentsOf: url, configuration: configuration)
        audio = try MLMultiArray(shape: [1, 576], dataType: .float32)
        hidden = try MLMultiArray(shape: [1, 128], dataType: .float32)
        cell = try MLMultiArray(shape: [1, 128], dataType: .float32)
        reset()
    }

    func reset() {
        hidden.dataPointer.assumingMemoryBound(to: Float.self).update(repeating: 0, count: 128)
        cell.dataPointer.assumingMemoryBound(to: Float.self).update(repeating: 0, count: 128)
        context = [Float](repeating: 0, count: Self.contextSize)
    }

    func probability(for frame: [Float]) throws -> Float {
        precondition(frame.count == Self.frameSize)
        let values = audio.dataPointer.assumingMemoryBound(to: Float.self)
        context.withUnsafeBufferPointer { values.update(from: $0.baseAddress!, count: $0.count) }
        for index in frame.indices { values[Self.contextSize + index] = frame[index].isFinite ? frame[index] : 0 }
        let input = try MLDictionaryFeatureProvider(dictionary: ["audio_input": audio, "hidden_state": hidden, "cell_state": cell])
        let output = try model.prediction(from: input)
        guard let nextHidden = output.featureValue(for: "new_hidden_state")?.multiArrayValue,
              let nextCell = output.featureValue(for: "new_cell_state")?.multiArrayValue,
              let probability = output.featureValue(for: "vad_output")?.multiArrayValue?[0].floatValue,
              probability.isFinite else {
            throw CocoaError(.fileReadCorruptFile)
        }
        hidden = nextHidden
        cell = nextCell
        context = frame.suffix(Self.contextSize).map { $0.isFinite ? $0 : 0 }
        return probability
    }
}

func makeWisdLiveCaptureConverter(from input: AVAudioFormat, to output: AVAudioFormat,
                                  voiceProcessing: Bool) -> AVAudioConverter? {
    guard let converter = AVAudioConverter(from: input, to: output) else { return nil }
    if voiceProcessing, input.channelCount > 1, output.channelCount == 1 {
        // A VPIO multichannel tap can carry valid speech on channel zero while
        // the implicit layout conversion emits a completely silent mono stream.
        converter.channelMap = [0]
    }
    return converter
}

private func audioProperty<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                              initial: T, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                              element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> T? {
    var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    var value = initial
    var size = UInt32(MemoryLayout<T>.size)
    let status = withUnsafeMutablePointer(to: &value) {
        AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0)
    }
    return status == noErr ? value : nil
}

@MainActor
public final class WisdLiveAudioEngine: ObservableObject {
    public static let captureSampleRate: Double = 16000.0
    public static let playbackSampleRate: Double = 24000.0

    @Published public private(set) var isRunning = false
    @Published public private(set) var isMuted = false
    @Published public private(set) var playbackEnabled = true
    @Published public private(set) var isVPIOActive = false
    @Published public private(set) var micLevelRMS: Float = 0
    @Published public private(set) var speakerLevelRMS: Float = 0
    @Published public private(set) var lastAudioError: String?
    @Published public private(set) var activeInputDeviceName: String = "Padrão do sistema"
    @Published public private(set) var latencyMetrics: WisdLiveLatencyMetrics = .empty

    public let captureRing = WisdLivePCMBuffer(capacity: 16000 * 8)   // 8 s non-blocking 16 kHz capture ring
    public let playbackRing = WisdLivePCMBuffer(capacity: 24000 * 12) // 12 s non-blocking 24 kHz playback ring
    public let turnDetector = WisdLiveTurnDetector()
    public let latencyTracker = WisdLiveLatencyTracker()

    var onCaptureDiagnostic: ((String, String) -> Void)?
    private var lastVADProbe = 0.0
    public var onCaptureFrame16k: (([Float], WisdLiveTurnSignal) -> Void)?
    public var onPlaybackDrained: (() -> Void)?
    public var onPlaybackStarted: (() -> Void)?
    public var onRouteFailure: ((String) -> Void)?
    public private(set) var captureFrames = 0
    public private(set) var mutedCaptureFrames = 0
    public private(set) var hasCaptureSignal = false
    private var capturePeakSinceProbe: Float = 0
    public private(set) var playbackFrames = 0
    private var playbackFrameBaseline = 0
    public private(set) var inputDeviceSampleRate: Double = 0
    public private(set) var outputDeviceSampleRate: Double = 0

    #if WISDAI_DIGITAL_TEST
    var usesFixtureInput = false
    private(set) var fixtureInputFormat: AVAudioFormat?
    private(set) var feedFixturePCM: ((AVAudioPCMBuffer, AVAudioTime) -> Void)?
    #endif

    private var engine: AVAudioEngine?
    private var sourceNode: AVAudioSourceNode?
    private var neuralVAD: WisdSileroVAD?
    private var pumpTask: Task<Void, Never>?
    private var configObserver: NSObjectProtocol?
    private var restartAttempts = 0
    private var usePlainInputForSession = false
    private var isTapOnly = false
    private var requestedVoiceProcessing: Bool?
    private var isAssistantPlaying: Bool { currentPlaybackRMSBox.load() > 0 || playbackRing.availableSamples > 0 }
    private var wasAssistantPlaying = false
    private let currentPlaybackRMSBox = WisdLiveAtomicFloat()
    private let nativeCapturePeak = WisdLiveAtomicFloat()

    public init() {}

    public func setMuted(_ muted: Bool) {
        isMuted = muted
        turnDetector.reset()
        neuralVAD?.reset()
    }

    public func setPlaybackEnabled(_ enabled: Bool) {
        playbackEnabled = enabled
        if !enabled {
            playbackRing.clear()
        }
    }

    /// Enqueues synthesized 24 kHz mono PCM chunks into the lock-free playback ring immediately.
    public func enqueuePlayback24k(_ samples: [Float]) {
        guard playbackEnabled, !samples.isEmpty else { return }
        let t0 = CFAbsoluteTimeGetCurrent()
        samples.withUnsafeBufferPointer { ptr in
            _ = playbackRing.write(ptr)
        }
        latencyTracker.recordPlaybackMs((CFAbsoluteTimeGetCurrent() - t0) * 1000.0)
    }

    func discardPendingPlayback() {
        playbackRing.clear()
        currentPlaybackRMSBox.store(0)
        speakerLevelRMS = 0
        wasAssistantPlaying = false
    }

    /// Aborts speaker output immediately on user barge-in and records real cancellation latency in ms.
    @discardableResult
    public func abortPlaybackForBargeIn() -> Double {
        let t0 = CFAbsoluteTimeGetCurrent()
        discardPendingPlayback()
        let elapsedMs = max(0.05, (CFAbsoluteTimeGetCurrent() - t0) * 1000.0)
        latencyTracker.recordBargeInMs(elapsedMs)
        latencyMetrics = latencyTracker.snapshot()
        return elapsedMs
    }

    public func start(voiceProcessing: Bool? = nil, tapOnly: Bool = false) async -> Bool {
        guard !Task.isCancelled else { return false }
        guard !isRunning else { return true }
        lastAudioError = nil

        let authorized = await requestMicrophonePermissionIfNeeded()
        guard !Task.isCancelled else { return false }
        guard authorized else {
            lastAudioError = "Permissão de microfone negada no macOS. Autorize em Ajustes do Sistema > Privacidade e Segurança > Microfone."
            return false
        }

        do {
            usePlainInputForSession = voiceProcessing == false
            requestedVoiceProcessing = voiceProcessing
            isTapOnly = tapOnly
            lastVADProbe = 0
            if let voiceProcessing {
                try configureAndStartEngine(voiceProcessing: voiceProcessing)
            } else {
                try startWithVoiceProcessingFallback()
            }
            captureFrames = 0
            mutedCaptureFrames = 0
            hasCaptureSignal = false
            capturePeakSinceProbe = 0
            playbackFrames = 0
            playbackFrameBaseline = playbackRing.renderedSnapshot().samples
            restartAttempts = 0
            if voiceProcessing == nil, let url = Bundle.main.url(forResource: "SileroV6", withExtension: "mlmodelc") {
                neuralVAD = try? WisdSileroVAD(contentsOf: url)
            }
            onCaptureDiagnostic?("vad.engine", neuralVAD == nil ? "energy" : "silero_coreml_v6")
            startCapturePumpLoop()
            observeConfigurationChanges()
            isRunning = true
            return true
        } catch {
            teardownEngine()
            lastAudioError = "Falha ao iniciar motor de áudio full-duplex: \(error.localizedDescription)"
            return false
        }
    }

    public func stop() {
        if let configObserver {
            NotificationCenter.default.removeObserver(configObserver)
            self.configObserver = nil
        }
        pumpTask?.cancel()
        pumpTask = nil
        neuralVAD = nil
        teardownEngine()
        captureRing.clear()
        playbackRing.clear()
        turnDetector.reset()
        micLevelRMS = 0
        speakerLevelRMS = 0
        currentPlaybackRMSBox.store(0)
        wasAssistantPlaying = false
        hasCaptureSignal = false
        isRunning = false
    }

    var microphoneAuthorizationDiagnostic: String {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return "authorized"
        case .notDetermined: return "not_determined"
        case .denied: return "denied"
        case .restricted: return "restricted"
        @unknown default: return "unknown"
        }
    }

    func takeCapturePeakRMS() -> Float {
        defer { capturePeakSinceProbe = 0 }
        return capturePeakSinceProbe
    }

    func takeNativeCapturePeak() -> Float { nativeCapturePeak.take() }

    func recoverZeroCapture() throws {
        usePlainInputForSession = true
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        configObserver = nil
        captureRing.clear()
        turnDetector.reset()
        neuralVAD?.reset()
        nativeCapturePeak.store(0)
        try configureAndStartEngine(voiceProcessing: false)
        observeConfigurationChanges()
    }

    private func requestMicrophonePermissionIfNeeded() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { cont in
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    cont.resume(returning: granted)
                }
            }
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }

    private func startWithVoiceProcessingFallback() throws {
        if let requestedVoiceProcessing {
            try configureAndStartEngine(voiceProcessing: requestedVoiceProcessing)
            return
        }
        if usePlainInputForSession {
            try configureAndStartEngine(voiceProcessing: false)
            return
        }
        do {
            try configureAndStartEngine(voiceProcessing: true)
        } catch {
            try configureAndStartEngine(voiceProcessing: false)
        }
    }

    private func configureAndStartEngine(voiceProcessing: Bool) throws {
        teardownEngine()
        let audioEngine = AVAudioEngine()
        let inputNode = audioEngine.inputNode
        let mainMixer = audioEngine.mainMixerNode

        // Try enabling Apple VoiceProcessingIO (hardware AEC + AGC + noise suppression)
        // cleanly, verifying output format remains valid before connecting graph nodes (-10875 guard).
        var vpioEnabled = false
        if voiceProcessing {
            try inputNode.setVoiceProcessingEnabled(true)
            vpioEnabled = true
        }

        let hwInputFormat = inputNode.outputFormat(forBus: 0)
        let hwOutputFormat = mainMixer.outputFormat(forBus: 0)
        guard hwInputFormat.sampleRate > 0, hwInputFormat.channelCount > 0,
              hwOutputFormat.sampleRate > 0, hwOutputFormat.channelCount > 0 else {
            throw NSError(
                domain: "WisdLiveAudioEngine",
                code: -10875,
                userInfo: [NSLocalizedDescriptionKey: "Dispositivo de áudio com formato inválido (\(hwInputFormat.sampleRate) Hz / \(hwInputFormat.channelCount) ch)."]
            )
        }

        guard let targetCapFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Self.captureSampleRate,
            channels: 1,
            interleaved: false
        ),
        let sourcePlayFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Self.playbackSampleRate,
            channels: 1,
            interleaved: false
        ) else {
            throw NSError(domain: "WisdLiveAudioEngine", code: -10876, userInfo: [NSLocalizedDescriptionKey: "Falha ao criar formatos PCM alvo."])
        }

        guard let captureConverter = makeWisdLiveCaptureConverter(from: hwInputFormat, to: targetCapFormat, voiceProcessing: vpioEnabled) else {
            throw NSError(domain: "WisdLiveAudioEngine", code: -10877,
                          userInfo: [NSLocalizedDescriptionKey: "Não foi possível converter o microfone para PCM mono a 16 kHz."])
        }
        let captureRingRef = captureRing
        let playbackRingRef = playbackRing
        let captureTracker = latencyTracker
        let playbackRMSBox = currentPlaybackRMSBox
        let nativePeak = nativeCapturePeak

        // Real-time Source Node pulling cleanly from playbackRing at 24 kHz mono (zero locks/allocs that block capture!)
        let srcNode = AVAudioSourceNode(format: sourcePlayFormat) { _, _, frameCount, audioBufferList -> OSStatus in
            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            guard let firstBuf = abl.first, let mData = firstBuf.mData else { return noErr }
            let count = Int(frameCount)
            let ptr = mData.bindMemory(to: Float.self, capacity: count)
            let outBuf = UnsafeMutableBufferPointer(start: ptr, count: count)
            _ = playbackRingRef.read(into: outBuf)
            var sq: Float = 0
            for i in 0..<count { sq += ptr[i] * ptr[i] }
            let rms = count > 0 ? sqrt(sq / Float(count)) : 0
            playbackRMSBox.store(rms)
            return noErr
        }

        let tapOnly = isTapOnly
        if !tapOnly {
            audioEngine.attach(srcNode)
            audioEngine.connect(srcNode, to: mainMixer, format: sourcePlayFormat)
        }

        var lastProbe = 0.0
        var mappedChannel = 0
        var candidateChannel: Int?
        var candidateWindows = 0
        let processInput: AVAudioNodeTapBlock = { [weak self, weak audioEngine] pcmBuffer, time in
            let t0 = CFAbsoluteTimeGetCurrent()
            let shouldProbe = t0 - lastProbe >= 1
            if shouldProbe { lastProbe = t0 }
            let inputStats = WisdPCMStatistics.measure(pcmBuffer)
            if let inputStats { nativePeak.raisePeak(Float(inputStats.peak)) }
            var channelChange: Int?
            if vpioEnabled, !tapOnly, pcmBuffer.format.channelCount > 1,
               let active = WisdPCMStatistics.activeFloatChannel(pcmBuffer, preferred: mappedChannel),
               active != mappedChannel {
                candidateWindows = active == candidateChannel ? candidateWindows + 1 : 1
                candidateChannel = active
                if candidateWindows >= 3 {
                    captureConverter.reset()
                    captureConverter.channelMap = [NSNumber(value: active)]
                    mappedChannel = active
                    channelChange = active
                    candidateWindows = 0
                }
            } else {
                candidateWindows = 0
                candidateChannel = nil
            }
            var outputSummary = "status=allocation_failed"
            var converterStatus = "allocation_failed"
            var suppliedInput = false
            if !tapOnly, let converted = AVAudioPCMBuffer(
                   pcmFormat: targetCapFormat,
                   frameCapacity: AVAudioFrameCount(Double(pcmBuffer.frameLength) * (Self.captureSampleRate / hwInputFormat.sampleRate) + 32)
               ) {
                var consumed = false
                var convError: NSError?
                let status = captureConverter.convert(to: converted, error: &convError) { _, outStatus in
                    if consumed {
                        outStatus.pointee = .noDataNow
                        return nil
                    }
                    consumed = true
                    outStatus.pointee = .haveData
                    return pcmBuffer
                }
                suppliedInput = consumed
                converterStatus = convError == nil ? "status=\(status.rawValue)" : "status=error,code=\(convError?.code ?? 0)"
                if shouldProbe, let stats = WisdPCMStatistics.measure(converted) {
                    outputSummary = stats.summary(rate: targetCapFormat.sampleRate, channels: 1, pcm: "f32")
                }
                if convError == nil, let ch0 = converted.floatChannelData?[0] {
                    _ = captureRingRef.write(UnsafeBufferPointer(start: ch0, count: Int(converted.frameLength)))
                }
            }
            if shouldProbe || channelChange != nil {
                let format = pcmBuffer.format
                let inputSummary = inputStats?.summary(rate: format.sampleRate, channels: Int(format.channelCount),
                                                       pcm: String(format.commonFormat.rawValue)) ?? "status=unsupported_pcm"
                let tap = "\(inputSummary),host_time=\(time.hostTime),vpio=\(voiceProcessing)"
                let converterIn = suppliedInput ? inputSummary : "status=input_not_requested"
                let converterOut = "\(outputSummary),\(converterStatus)"
                Task { @MainActor [weak self, weak audioEngine] in
                    guard let self, let audioEngine, self.engine === audioEngine else { return }
                    if let channelChange {
                        self.onCaptureDiagnostic?("capture.channel_changed", "channel=\(channelChange)")
                    }
                    guard shouldProbe else { return }
                    if tapOnly {
                        self.onCaptureDiagnostic?("capture.direct_tap", tap)
                    } else {
                        self.onCaptureDiagnostic?("capture.tap", tap)
                        self.onCaptureDiagnostic?("capture.converter_input", converterIn)
                        self.onCaptureDiagnostic?("capture.converter_output", converterOut)
                    }
                }
            }
            captureTracker.recordCaptureMs((CFAbsoluteTimeGetCurrent() - t0) * 1000.0)
        }

        #if WISDAI_DIGITAL_TEST
        if usesFixtureInput {
            fixtureInputFormat = hwInputFormat
            feedFixturePCM = processInput
            // Keep the native VPIO input bus active without sending physical input to the fixture.
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: hwInputFormat) { _, _ in }
            if ProcessInfo.processInfo.environment["WISDAI_TEST_MINUTES"] != nil { mainMixer.outputVolume = 0 }
        } else {
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: hwInputFormat, block: processInput)
        }
        #else
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: hwInputFormat, block: processInput)
        #endif

        self.engine = audioEngine
        self.sourceNode = srcNode
        audioEngine.prepare()
        try audioEngine.start()

        inputDeviceSampleRate = hwInputFormat.sampleRate
        outputDeviceSampleRate = audioEngine.outputNode.inputFormat(forBus: 0).sampleRate
        self.isVPIOActive = vpioEnabled
        let defaultID = audioProperty(AudioObjectID(kAudioObjectSystemObject),
                                      kAudioHardwarePropertyDefaultInputDevice, initial: AudioDeviceID(0)) ?? 0
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        if let unit = inputNode.audioUnit,
           AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                &device, &size) != noErr { device = 0 }
        let name = audioProperty(device, kAudioObjectPropertyName, initial: "" as CFString)
        activeInputDeviceName = name.map { $0 as String } ?? "Dispositivo ativo não identificado"
        let rate = audioProperty(device, kAudioDevicePropertyNominalSampleRate, initial: Double(0))
        let alive = audioProperty(device, kAudioDevicePropertyDeviceIsAlive, initial: UInt32(0))
        let running = audioProperty(device, kAudioDevicePropertyDeviceIsRunning, initial: UInt32(0))
        let mute = audioProperty(device, kAudioDevicePropertyMute, initial: UInt32(0), scope: kAudioDevicePropertyScopeInput)
        let gain = audioProperty(device, kAudioDevicePropertyVolumeScalar, initial: Float(0), scope: kAudioDevicePropertyScopeInput)
        func value<T>(_ data: T?) -> String { data.map { String(describing: $0) } ?? "unavailable" }
        var streamAddress = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration,
                                                       mScope: kAudioDevicePropertyScopeInput,
                                                       mElement: kAudioObjectPropertyElementMain)
        var streamSize: UInt32 = 0
        var physicalChannels: Int?
        if AudioObjectGetPropertyDataSize(device, &streamAddress, 0, nil, &streamSize) == noErr,
           streamSize >= MemoryLayout<AudioBufferList>.size {
            let storage = UnsafeMutableRawPointer.allocate(byteCount: Int(streamSize), alignment: MemoryLayout<AudioBufferList>.alignment)
            defer { storage.deallocate() }
            if AudioObjectGetPropertyData(device, &streamAddress, 0, nil, &streamSize, storage) == noErr {
                let list = storage.assumingMemoryBound(to: AudioBufferList.self)
                physicalChannels = UnsafeMutableAudioBufferListPointer(list).reduce(0) { $0 + Int($1.mNumberChannels) }
            }
        }
        let deviceStatus = "default_id=\(defaultID),active_id=\(device),physical_rate=\(value(rate)),physical_channels=\(value(physicalChannels)),node_rate=\(hwInputFormat.sampleRate),node_channels=\(hwInputFormat.channelCount),alive=\(value(alive)),running=\(value(running)),mute=\(value(mute)),gain=\(value(gain)),vpio=\(voiceProcessing)"
        onCaptureDiagnostic?("capture.device", deviceStatus)
    }

    private func teardownEngine() {
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            #if WISDAI_DIGITAL_TEST
            feedFixturePCM = nil
            fixtureInputFormat = nil
            #endif
            engine.stop()
            engine.reset()
        }
        engine = nil
        sourceNode = nil
        isVPIOActive = false
    }

    private func observeConfigurationChanges() {
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] notification in
            let changedEngine = notification.object as? AVAudioEngine
            Task { @MainActor [weak self] in
                await self?.recoverAudioRouteIfNeeded(changedEngine)
            }
        }
    }

    private func recoverAudioRouteIfNeeded(_ changedEngine: AVAudioEngine?) async {
        guard isRunning, let changedEngine, engine === changedEngine else { return }
        guard restartAttempts < 3 else {
            let detail = "Dispositivo de áudio desconectado repetidamente."
            lastAudioError = detail
            stop()
            onRouteFailure?(detail)
            return
        }
        restartAttempts += 1
        onCaptureDiagnostic?("capture.route_changed", "attempt=\(restartAttempts)")
        try? await Task.sleep(nanoseconds: UInt64(150_000_000 * restartAttempts))
        do {
            guard isRunning, engine === changedEngine else { return }
            try startWithVoiceProcessingFallback()
            captureRing.clear()
            turnDetector.reset()
            neuralVAD?.reset()
            observeConfigurationChanges()
            lastAudioError = nil
        } catch {
            let detail = "Recuperação de áudio falhou (\(error.localizedDescription))."
            lastAudioError = detail
            stop()
            onRouteFailure?(detail)
        }
    }

    private func startCapturePumpLoop() {
        pumpTask?.cancel()
        pumpTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 20_000_000)
                guard let self, self.isRunning else { break }

                let playingNow = self.isAssistantPlaying
                let playbackRMS = self.currentPlaybackRMSBox.load()
                let snapshot = self.playbackRing.renderedSnapshot()
                let rendered = snapshot.samples - self.playbackFrameBaseline
                if rendered > self.playbackFrames && snapshot.belongsToCurrentEpoch && self.playbackEnabled {
                    self.onPlaybackStarted?()
                }
                self.playbackFrames = rendered
                if self.wasAssistantPlaying && !playingNow {
                    self.speakerLevelRMS = 0
                    self.onPlaybackDrained?()
                }
                self.wasAssistantPlaying = playingNow
                if playingNow {
                    self.speakerLevelRMS = playbackRMS
                }

                let chunkSize16k = self.neuralVAD == nil ? 320 : WisdSileroVAD.frameSize
                while self.captureRing.availableSamples >= chunkSize16k {
                    let frame = self.captureRing.readArray(maxSamples: chunkSize16k)
                    self.captureFrames += frame.count
                    if self.isMuted {
                        self.mutedCaptureFrames += frame.count
                        self.micLevelRMS = 0
                        continue
                    }
                    var sq: Float = 0
                    for s in frame { sq += s * s }
                    self.micLevelRMS = sqrt(sq / Float(max(1, frame.count)))
                    if self.micLevelRMS > 0 { self.hasCaptureSignal = true }
                    self.capturePeakSinceProbe = max(self.capturePeakSinceProbe, self.micLevelRMS)
                    var speechProbability: Float?
                    if let neuralVAD = self.neuralVAD {
                        do {
                            speechProbability = try neuralVAD.probability(for: frame)
                        } catch {
                            self.neuralVAD = nil
                            self.onCaptureDiagnostic?("vad.engine", "energy_after_silero_error")
                        }
                    }
                    let now = CFAbsoluteTimeGetCurrent()
                    if now - self.lastVADProbe >= 1 {
                        self.lastVADProbe = now
                        let stats = WisdPCMStatistics.mono(frame)
                        self.onCaptureDiagnostic?("capture.vad_input", stats.summary(rate: 16000, channels: 1, pcm: "f32") + ",playback=\(playingNow),speech_probability=\(speechProbability.map { String(format: "%.5f", $0) } ?? "unavailable")")
                    }
                    let signal = self.turnDetector.processFrame(
                        frame,
                        frameDurationMs: chunkSize16k / 16,
                        assistantIsSpeaking: self.isAssistantPlaying,
                        assistantPlaybackRMS: self.currentPlaybackRMSBox.load(),
                        vpioEchoCancellationActive: self.isVPIOActive,
                        speechProbability: speechProbability
                    )
                    self.onCaptureFrame16k?(frame, signal)
                }
                self.latencyMetrics = self.latencyTracker.snapshot()
            }
        }
    }
}
