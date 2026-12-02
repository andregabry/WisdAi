import AVFoundation
import Foundation

@main struct LiveCoordinatorEndToEnd {
    @MainActor static func main() async throws {
        let args = Array(CommandLine.arguments.dropFirst())
        precondition(args.count == 3)
        let workspace = Workspace()
        let db = ChatStorage.shared
        let chat = "voice-fixture"
        let history = [Message(author: "Você", text: "O codinome acordado foi Aurora.")] +
            (1...100).map { Message(author: "Você", text: "Revisão da documentação, capítulo \($0).") }
        db.upsertConversation(Conversation(id: chat, title: "Voice integration fixture", cwd: NSTemporaryDirectory(), agyConversationId: nil))
        db.saveMessages(history, for: chat)
        workspace.selected = chat
        workspace.project = URL(fileURLWithPath: args[0]).deletingLastPathComponent()

        let fileName = "notas.md"
        let fileContent = "# Manutenção semanal"
        workspace.attachments = [Attachment(
            name: fileName, input: ["type": "text", "text": "Arquivo anexado: \(fileName)\n\n\(fileContent)"],
            conversationID: chat, projectPath: workspace.resolvedProjectContext.absoluteDirectoryPath
        )]
        let bridge = WisdLiveCoreBridge(workspace: workspace)
        let attached = bridge.readAttachedText(named: fileName)
        precondition(attached.speech.contains(fileContent) && !attached.transcript.contains(fileContent))
        precondition(!bridge.readAttachedText(named: "../notas.md").speech.contains(fileContent))
        workspace.selected = "another-chat"
        precondition(!bridge.readAttachedText(named: nil).speech.contains(fileContent))
        workspace.selected = chat

        workspace.messages = db.loadMessages(for: chat)
        let live = WisdLiveCoordinator(workspace: workspace)
        live.privacyPolicy.persistTranscripts = true
        live.selectedEngine = .lfm3AudioMLX4Bit
        live.audioEngine.usesFixtureInput = true
        live.presentSession()
        defer { live.dismissSession() }

        func wait(_ label: String, limit: Int, until condition: () -> Bool) async throws {
            let deadline = SuspendingClock.now + .seconds(limit)
            while !condition(), .now < deadline {
                if live.phase == .error {
                    throw NSError(domain: "LiveCoordinatorEndToEnd", code: 1,
                                  userInfo: [NSLocalizedDescriptionKey: live.statusBanner ?? label])
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            guard condition() else {
                throw NSError(domain: "LiveCoordinatorEndToEnd", code: 2,
                              userInfo: [NSLocalizedDescriptionKey: label])
            }
        }

        let engine = live.audioEngine
        func playFixture(_ path: String?, duration: Double = 0, gain: Float = 1) async throws {
            guard let format = engine.fixtureInputFormat, let feed = engine.feedFixturePCM else {
                throw CocoaError(.fileReadUnknown)
            }
            let rate = format.sampleRate
            let signal: [Float]
            if let path {
                let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
                let pcm = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
                try file.read(into: pcm)
                let input = UnsafeBufferPointer(start: pcm.floatChannelData![0], count: Int(pcm.frameLength))
                signal = (0..<Int(Double(input.count) * rate / pcm.format.sampleRate)).map {
                    input[Int(Double($0) * pcm.format.sampleRate / rate)] * gain
                }
            } else {
                signal = Array(repeating: 0.0001, count: Int(rate * duration))
            }
            for offset in stride(from: 0, to: signal.count, by: 1024) {
                let count = min(1024, signal.count - offset)
                let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))!
                buffer.frameLength = AVAudioFrameCount(count)
                guard let channels = buffer.floatChannelData else { throw CocoaError(.fileReadCorruptFile) }
                for channel in 0..<Int(format.channelCount) {
                    let pointer = channels[format.isInterleaved ? 0 : channel]
                    for frame in 0..<count {
                        pointer[frame * buffer.stride + (format.isInterleaved ? channel : 0)] = signal[offset + frame]
                    }
                }
                feed(buffer, AVAudioTime(sampleTime: AVAudioFramePosition(offset), atRate: rate))
                try await Task.sleep(for: .milliseconds(12))
            }
        }

        func awaitGreeting() async throws {
            try await wait("Engine did not load", limit: 45) { engine.feedFixturePCM != nil && live.phase != .loadingEngine }
            try await playFixture(nil, duration: 0.6)
            try await wait("Greeting did not render", limit: 15) { engine.playbackFrames > 0 && live.phase == .listening }
        }
        let olderFact = Message(author: "Você", text: "O codinome para a próxima revisão é Aurora.")
        let paraphrase = WisdLiveCoreBridge.relevantPriorUserMessages([olderFact], query: "Qual apelido você lembra?")
        precondition(paraphrase.first?.text == olderFact.text, "Recall using a paraphrase lost the stored fact")
        try await awaitGreeting()
        func exchange(fixture: Int, gain: Float = 1) async throws {
            let earlier = engine.playbackFrames
            let recognized = live.recognizedVoiceTurns
            try await playFixture(args[fixture], gain: gain)
            try await playFixture(nil, duration: 1.1)
            try await wait("Response did not render and drain", limit: 30) {
                engine.playbackFrames > earlier && live.phase == .listening && live.recognizedVoiceTurns == recognized + 1
            }
        }
        func requireRecall(_ fact: String = "Aurora") throws {
            let reply = live.transcript.last(where: { $0.role == "JARVIS" })?.text ?? ""
            guard reply.localizedCaseInsensitiveContains(fact) else {
                throw NSError(domain: "LiveCoordinatorEndToEnd", code: 3,
                              userInfo: [NSLocalizedDescriptionKey: "Persistent fact was not recovered"])
            }
        }
        try await exchange(fixture: 0, gain: 0.22)
        try requireRecall()
        try await exchange(fixture: 1)
        precondition(live.transcript.last?.taskState == .completed, "Core project status did not complete")

        if ProcessInfo.processInfo.environment["WISDAI_TEST_RESTART"] == "1" {
            live.dismissSession()
            workspace.messages = db.loadMessages(for: chat)
            live.presentSession()
            try await awaitGreeting()
            try await exchange(fixture: 0)
            try requireRecall()

            let secondChat = "second-voice-fixture"
            db.upsertConversation(Conversation(id: secondChat, title: "Second fixture", cwd: NSTemporaryDirectory(), agyConversationId: nil))
            db.saveMessages([Message(author: "Você", text: "O codinome acordado foi Horizonte.")] + Array(history.dropFirst()), for: secondChat)
            workspace.selected = secondChat
            workspace.messages = db.loadMessages(for: secondChat)
            try await exchange(fixture: 0)
            try requireRecall("Horizonte")
            precondition(!live.transcript.contains(where: { $0.text.localizedCaseInsensitiveContains("Aurora") }))
            print("PASS: persisted context recovered after worker restart and isolated after chat switch")
            workspace.selected = chat
            workspace.messages = db.loadMessages(for: chat)
        }
        precondition(live.pipelineEvents.contains(where: { $0.contains("vad.engine") && $0.contains("silero_coreml_v6") }))
        precondition(live.pipelineEvents.contains(where: { $0.contains("capture.converter_output") }))
        precondition(live.pipelineEvents.contains(where: { $0.contains("turn.context") }))

        let limit = Int(ProcessInfo.processInfo.environment["WISDAI_TEST_MINUTES"] ?? "") ?? 0
        let started = SuspendingClock.now
        let deadline = started + .seconds(limit * 60)
        var turns = 0
        while .now < deadline {
            turns += 1
            try await exchange(fixture: 2)
            if [10, 25, 50, 100].contains(turns) {
                workspace.messages = db.loadMessages(for: chat)
                try await exchange(fixture: 0)
                try requireRecall()
                print("PASS durable recall after \(turns) generated turns, history=\(workspace.messages.count)")
            }
            if turns.isMultiple(of: 10) {
                print("progress turns=\(turns), elapsed=\(started.duration(to: .now)), history=\(workspace.messages.count)")
                fflush(stdout)
            }
        }
        if limit > 0 { print("PASS duration=\(started.duration(to: .now)), turns=\(turns)") }
        print("PASS: fixture PCM → AVAudioConverter → Silero → coordinator → real LFM3 → Core Audio, ChatStorage long context and Core")
    }
}
