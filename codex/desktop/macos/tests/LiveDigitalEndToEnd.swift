import AVFoundation
import Foundation

final class DigitalTestWorker: @unchecked Sendable {
    let child = Process()
    let input = Pipe()
    let output = Pipe()
    private var pending = Data()

    init(_ paths: [String]) throws {
        child.executableURL = URL(fileURLWithPath: paths[0])
        child.arguments = [paths[1], paths[0], paths[2]]
        child.standardInput = input
        child.standardOutput = output
        try child.run()
    }

    func receive() throws -> [String: String] {
        while pending.firstIndex(of: 10) == nil {
            let data = output.fileHandleForReading.availableData
            guard !data.isEmpty else { throw CocoaError(.fileReadUnknown) }
            pending.append(data)
        }
        let newline = pending.firstIndex(of: 10)!
        let result = try JSONDecoder().decode([String: String].self, from: pending[..<newline])
        pending.removeSubrange(...newline)
        return result
    }

    func submit(_ samples: [Float]) throws {
        let data = samples.withUnsafeBufferPointer { Data(buffer: $0) }
        try input.fileHandleForWriting.write(contentsOf: Data((data.base64EncodedString() + "\n").utf8))
    }

    func nextAudio() throws -> [Float]? {
        let event = try receive()
        if event["op"] == "done" { return nil }
        guard let pcm = event["pcm"], let bytes = Data(base64Encoded: pcm), bytes.count.isMultiple(of: 4) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return bytes.withUnsafeBytes { raw in
            stride(from: 0, to: raw.count, by: 4).map { raw.loadUnaligned(fromByteOffset: $0, as: Float.self) }
        }
    }
}

@main struct LiveDigitalEndToEnd {
    @MainActor static func main() async throws {
        let paths = Array(CommandLine.arguments.dropFirst())
        guard paths.count == 4 else { throw CocoaError(.fileReadInvalidFileName) }
        let worker = try DigitalTestWorker(paths)
        defer { if worker.child.isRunning { worker.child.terminate() } }
        let ready = try await Task.detached { try worker.receive() }.value
        precondition(ready["op"] == "ready")
        print("worker ready")
        fflush(stdout)
        let engine = WisdLiveAudioEngine()
        var neuralActive = false
        var firstRender: ContinuousClock.Instant?
        var drained = true
        engine.onCaptureDiagnostic = { step, detail in
            if step == "vad.engine" { neuralActive = detail == "silero_coreml_v6" }
        }
        engine.onPlaybackStarted = { if firstRender == nil { firstRender = .now } }
        engine.onPlaybackDrained = { drained = true }
        let started = await engine.start()
        precondition(started && neuralActive && engine.isVPIOActive)
        defer { engine.stop() }
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: paths[3]))
        let pcm = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: pcm)
        let signal = Array(UnsafeBufferPointer(start: pcm.floatChannelData![0], count: Int(pcm.frameLength)))
        let vad = try WisdSileroVAD(contentsOf: Bundle.main.url(forResource: "SileroV6", withExtension: "mlmodelc")!)
        let detector = WisdLiveTurnDetector()
        let count = max(1, Int(ProcessInfo.processInfo.environment["WISDAI_TEST_TURNS"] ?? "") ?? 2)
        var renderTimes: [Double] = []
        for turn in 1...count {
            detector.reset()
            vad.reset()
            let samples = signal + [Float](repeating: 0, count: 16_000)
            var endpoints = 0
            for index in stride(from: 0, through: samples.count - 512, by: 512) {
                let frame = Array(samples[index..<index+512])
                let result = detector.processFrame(frame, frameDurationMs: 32, assistantIsSpeaking: false,
                                                     assistantPlaybackRMS: 0, vpioEchoCancellationActive: true,
                                                     speechProbability: try  vad.probability(for:frame))
                if case .endOfTurn = result { endpoints += 1 }
            }
            precondition(endpoints == 1)
            let spoken = signal
            let submitted = ContinuousClock.now
            firstRender = nil
            drained = false
            try await Task.detached { try worker.submit(spoken) }.value
            var responseSamples = 0
            while let audio = try await Task.detached(operation: { try worker.nextAudio() }).value {
                responseSamples += audio.count
                drained = false
                engine.enqueuePlayback24k(audio)
            }
            precondition(responseSamples > 0)
            let renderDeadline = ContinuousClock.now + .seconds(2)
            while firstRender == nil, .now < renderDeadline { try await Task.sleep(for: .milliseconds(10)) }
            guard let firstRender else { throw CocoaError(.fileReadUnknown) }
            let duration = submitted.duration(to: firstRender).components
            let elapsedMs = Double(duration.seconds) * 1000 + Double(duration.attoseconds) / 1e15
            renderTimes.append(elapsedMs)
            print("PASS digital turn \(turn), fixture_samples=\(spoken.count), reply_samples=\(responseSamples), submit_to_render_ms=\(elapsedMs)")
            fflush(stdout)
            let drainDeadline = ContinuousClock.now + .seconds(10)
            while (!drained || engine.playbackRing.availableSamples > 0), .now < drainDeadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            precondition(drained && engine.playbackRing.availableSamples == 0)
        }
        let sortedTimes = renderTimes.sorted()
        func percentile(_ fraction: Double) -> Double {
            sortedTimes[Int(ceil(fraction * Double(sortedTimes.count))) - 1]
        }
        print(String(format: "submit_to_render_ms n=%d p50=%.1f p95=%.1f p99=%.1f",
                     sortedTimes.count, percentile(0.50), percentile(0.95), percentile(0.99)))
        try worker.input.fileHandleForWriting.close()
        worker.child.waitUntilExit()
        precondition(worker.child.terminationStatus == 0)
    }
}
