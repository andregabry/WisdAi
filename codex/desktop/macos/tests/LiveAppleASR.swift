import AVFoundation
import Foundation
import Speech

func measure<Result: SpeechModuleResult>(
    _ path: String, module: any SpeechModule, results: some AsyncSequence<Result, any Error>,
    vocabulary: [String]
) async throws where Result: Sendable {
    let analyzer = SpeechAnalyzer(modules: [module])
    if !vocabulary.isEmpty {
        let context = AnalysisContext()
        context.contextualStrings = [.general: vocabulary]
        try await analyzer.setContext(context)
    }
    let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
    let start = ContinuousClock.now
    try await analyzer.start(inputAudioFile: file, finishAfterFile: true)
    var final = ""
    var firstResultMs: Double?
    func milliseconds() -> Double {
        let duration = start.duration(to: .now).components
        return Double(duration.seconds) * 1000 + Double(duration.attoseconds) / 1e15
    }
    for try await result in results {
        if firstResultMs == nil { firstResultMs = milliseconds() }
        if result.isFinal {
            if let speech = result as? SpeechTranscriber.Result {
                final += String(speech.text.characters)
            } else if let dictation = result as? DictationTranscriber.Result {
                final += String(dictation.text.characters)
            }
        }
    }
    let record: [String: Any] = [
        "file": URL(fileURLWithPath: path).lastPathComponent,
        "transcript": final,
        "ms": milliseconds(),
        "first_result_ms": firstResultMs as Any? ?? NSNull(),
        "context_terms": vocabulary.count,
    ]
    print(String(decoding: try JSONSerialization.data(withJSONObject: record), as: UTF8.self))
}

let locale = Locale(identifier: "pt-BR")
let environment = ProcessInfo.processInfo.environment
let vocabulary = (environment["WISDAI_ASR_VOCABULARY"] ?? "").split(separator: "|").prefix(100).map(String.init)
for path in CommandLine.arguments.dropFirst() {
    if environment["WISDAI_ASR_DICTATION"] == "1" {
        let recognizer = DictationTranscriber(locale: locale, preset: .progressiveShortDictation)
        try await measure(path, module: recognizer, results: recognizer.results, vocabulary: vocabulary)
    } else {
        let recognizer = SpeechTranscriber(locale: locale, preset: .transcription)
        try await measure(path, module: recognizer, results: recognizer.results, vocabulary: [])
    }
}
