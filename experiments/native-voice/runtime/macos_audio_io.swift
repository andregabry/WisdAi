import AVFoundation
import Foundation

// Lightweight native macOS AVAudioEngine duplex helper for WisdAI Native Voice Lab.
// Commands read from stdin:
//   PLAY_WAV <path>
//   STOP
//   START_MIC
//   STOP_MIC
//   QUIT
// Events emitted on stdout:
//   READY
//   PLAY_STARTED <path>
//   PLAY_DONE
//   PLAY_STOPPED <latency_ms>
//   MIC_SEGMENT <wav_path>
//   ERROR <message>

final class NativeLabAudioHost {
    private let playbackEngine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let captureEngine = AVAudioEngine()
    private var captureRunning = false
    private let lock = NSLock()

    private var activeSpeechSamples: [Float] = []
    private var isCapturingSpeech = false
    private var lastSpeechTs: Double = 0
    private var speechStartTs: Double = 0
    private var segmentIndex = 0
    private var captureSampleRate: Double = 16_000
    private let tempDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        .appendingPathComponent("wisdai-native-voice-lab-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)

    init() throws {
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        playbackEngine.attach(player)
        let fmt = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        playbackEngine.connect(player, to: playbackEngine.mainMixerNode, format: fmt)
        try playbackEngine.start()
        emit("READY")
    }

    func playWav(path: String) {
        let url = URL(fileURLWithPath: path)
        do {
            let file = try AVAudioFile(forReading: url)
            lock.withLock {
                player.stop()
                if playbackEngine.isRunning == false {
                    try? playbackEngine.start()
                }
                let nodeFormat = player.outputFormat(forBus: 0)
                if file.processingFormat.sampleRate != nodeFormat.sampleRate || file.processingFormat.channelCount != nodeFormat.channelCount {
                    playbackEngine.disconnectNodeOutput(player)
                    playbackEngine.connect(player, to: playbackEngine.mainMixerNode, format: file.processingFormat)
                }
            }
            emit("PLAY_STARTED \(path)")
            player.scheduleFile(file, at: nil) { [weak self] in
                self?.emit("PLAY_DONE")
            }
            player.play()
        } catch {
            emit("ERROR playback failed: \(error.localizedDescription)")
        }
    }

    func stopPlayback() {
        let t0 = DispatchTime.now().uptimeNanoseconds
        lock.withLock {
            player.stop()
        }
        let ms = Double(DispatchTime.now().uptimeNanoseconds &- t0) / 1_000_000.0
        emit(String(format: "PLAY_STOPPED %.3f", ms))
    }

    func startMic() {
        lock.lock()
        if captureRunning {
            lock.unlock()
            return
        }
        lock.unlock()
        let input = captureEngine.inputNode
        let hwFmt = input.outputFormat(forBus: 0)
        captureSampleRate = hwFmt.sampleRate > 0 ? hwFmt.sampleRate : 48_000
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: hwFmt) { [weak self] buf, _ in
            self?.processMicBuffer(buf)
        }
        do {
            try captureEngine.start()
            lock.withLock { captureRunning = true }
            emit("MIC_STARTED \(Int(captureSampleRate))Hz")
        } catch {
            emit("ERROR mic start failed: \(error.localizedDescription)")
        }
    }

    func stopMic() {
        lock.withLock {
            guard captureRunning else { return }
            captureEngine.inputNode.removeTap(onBus: 0)
            captureEngine.stop()
            captureRunning = false
        }
        emit("MIC_STOPPED")
    }

    private func processMicBuffer(_ buffer: AVAudioPCMBuffer) {
        guard let ch = buffer.floatChannelData else { return }
        let n = Int(buffer.frameLength)
        guard n > 0 else { return }
        let ptr = ch[0]
        var sumSq: Double = 0
        var chunk = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let s = ptr[i]
            chunk[i] = s
            sumSq += Double(s * s)
        }
        let rms = sqrt(sumSq / Double(n))
        let now = Date().timeIntervalSince1970

        lock.lock()
        defer { lock.unlock() }
        let speechThresh = 0.018
        if rms >= speechThresh {
            if !isCapturingSpeech {
                isCapturingSpeech = true
                speechStartTs = now
                activeSpeechSamples.removeAll(keepingCapacity: true)
            }
            lastSpeechTs = now
            activeSpeechSamples.append(contentsOf: chunk)
        } else if isCapturingSpeech {
            activeSpeechSamples.append(contentsOf: chunk)
            if (now - lastSpeechTs) >= 0.72 {
                let dur = now - speechStartTs
                let captured = activeSpeechSamples
                activeSpeechSamples.removeAll(keepingCapacity: false)
                isCapturingSpeech = false
                if dur >= 0.35 {
                    segmentIndex += 1
                    let outURL = tempDir.appendingPathComponent("mic_seg_\(segmentIndex).wav")
                    write16kWav(samples: captured, fromRate: captureSampleRate, to: outURL)
                    emit("MIC_SEGMENT \(outURL.path)")
                }
            }
        }
    }

    private func write16kWav(samples: [Float], fromRate: Double, to url: URL) {
        let ratio = max(1.0, fromRate / 16_000.0)
        var mono16k: [Float] = []
        mono16k.reserveCapacity(Int(Double(samples.count) / ratio) + 1)
        var idx = 0.0
        while Int(idx) < samples.count {
            mono16k.append(samples[Int(idx)])
            idx += ratio
        }
        var pcm = Data(capacity: mono16k.count * 2)
        for s in mono16k {
            var i16 = Int16(max(-1.0, min(1.0, s)) * Float(Int16.max)).littleEndian
            pcm.append(Data(bytes: &i16, count: 2))
        }
        var header = Data(capacity: 44)
        func u32(_ v: UInt32) { var le = v.littleEndian; header.append(Data(bytes: &le, count: 4)) }
        func u16(_ v: UInt16) { var le = v.littleEndian; header.append(Data(bytes: &le, count: 2)) }
        header.append(Data("RIFF".utf8)); u32(UInt32(36 + pcm.count))
        header.append(Data("WAVEfmt ".utf8)); u32(16); u16(1); u16(1); u32(16_000); u32(32_000); u16(2); u16(16)
        header.append(Data("data".utf8)); u32(UInt32(pcm.count))
        var full = header; full.append(pcm)
        try? full.write(to: url, options: .atomic)
    }

    func shutdown() {
        stopMic()
        stopPlayback()
        playbackEngine.stop()
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func emit(_ line: String) {
        print(line)
        fflush(stdout)
    }
}

do {
    let host = try NativeLabAudioHost()
    while let line = readLine() {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "QUIT" {
            host.shutdown()
            break
        } else if trimmed == "STOP" {
            host.stopPlayback()
        } else if trimmed == "START_MIC" {
            host.startMic()
        } else if trimmed == "STOP_MIC" {
            host.stopMic()
        } else if trimmed.hasPrefix("PLAY_WAV ") {
            let p = String(trimmed.dropFirst("PLAY_WAV ".count))
            host.playWav(path: p)
        }
    }
} catch {
    print("ERROR init: \(error.localizedDescription)")
    exit(1)
}
