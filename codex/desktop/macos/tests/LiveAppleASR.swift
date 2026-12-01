import AVFoundation
import Foundation
import Speech

let paths = CommandLine.arguments.dropFirst()
for path in paths {
    let recognizer = SpeechTranscriber(locale: Locale(identifier: "pt-BR"), preset: .transcription)
    let analyzer = SpeechAnalyzer(modules: [recognizer])
    let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
    let start = ContinuousClock.now
    try await analyzer.start(inputAudioFile: file, finishAfterFile: true)
    var final = ""
    for try await result in recognizer.results where result.isFinal {
        final += String(result.text.characters)
    }
    let duration = start.duration(to: .now).components
    let ms = Double(duration.seconds) * 1000 + Double(duration.attoseconds) / 1e15
    let record: [String: Any] = ["file": URL(fileURLWithPath: path).lastPathComponent, "transcript": final, "ms": ms]
    print(String(decoding: try JSONSerialization.data(withJSONObject: record), as: UTF8.self))
}
