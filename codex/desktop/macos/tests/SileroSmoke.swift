import AVFoundation
import Foundation

@main struct CoreMLSmoke {
    static func main() throws {
        let model = try WisdSileroVAD(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: CommandLine.arguments[2]))
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: buffer)
        precondition(file.processingFormat.sampleRate == 16_000 && file.processingFormat.channelCount == 1)
        let signal = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
        let silence = [Float](repeating: 0, count: 16000)
        let speech = signal + silence
        var seed: UInt32 = 12
        func noise(_ count: Int) -> [Float] {
            (0..<count).map { _ in
                seed = seed &* 1664525 &+ 1013904223
                return (Float(seed) / Float(UInt32.max) - 0.5) * 0.012
            }
        }
        let fixtures: [(String,[Float],Int)] = [
            ("normal",speech,1),
            ("quiet",signal.map { $0 * 0.15 } + silence,1),
            ("distant_proxy",zip(signal,noise(signal.count)).map { $0 * 0.15 + $1 } + silence,1),
            ("ambient_noise",noise(32_000),0),
            ("silence",silence,0),
            ("short",Array(signal.prefix(16_000)) + silence,1),
            ("long",signal + signal + signal + silence,1),
            ("pause",signal + Array(silence.prefix(4_800)) + signal + silence,1),
            ("interruption",speech,1),
            ("multiple_turns",speech + silence + speech,2)
        ]
        for (name,fixture,expected) in fixtures {
            model.reset()
            let detector = WisdLiveTurnDetector()
            var peak: Float = 0
            var ends = 0
            var barged = false
            for i in stride(from: 0, through: fixture.count - 512, by: 512) {
                let frame = Array(fixture[i..<i+512])
                let probability = try model.probability(for: frame)
                peak = max(peak, probability)
                let result = detector.processFrame(frame, frameDurationMs: 32, assistantIsSpeaking: name == "interruption" && !barged,
                                                   assistantPlaybackRMS: 0.03, vpioEchoCancellationActive: true, speechProbability: probability)
                if case .bargeInDetected = result { barged = true }
                if case .endOfTurn = result { ends += 1 }
            }
            print("\(name): probability=\(peak), endpoints=\(ends), barge=\(barged)")
            fflush(stdout)
            precondition(expected == ends && (name != "interruption" || barged))
        }
    }
}
