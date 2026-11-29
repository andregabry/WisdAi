import SwiftUI

struct WisdLiveVoiceOrb: View {
    @ObservedObject var coordinator: WisdLiveCoordinator
    @ObservedObject var audio: WisdLiveAudioEngine
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var activity: Double {
        switch coordinator.phase {
        case .listening: return audio.isMuted ? 0 : min(1, Double(audio.micLevelRMS) * 7)
        case .speaking: return min(1, Double(audio.speakerLevelRMS) * 5)
        default: return 0
        }
    }

    var body: some View {
        let accent = coordinator.currentPersonality.id == WisdLivePersonalityProfile.ultron.id
            ? Color(red: 1, green: 0.24, blue: 0.13)
            : Color(red: 0.17, green: 0.67, blue: 1)
        let failed = coordinator.phase == .error
        let paused = coordinator.phase == .pausedResourceLimit
        VStack(spacing: 6) {
            TimelineView(.animation(minimumInterval: 1.0 / 24, paused: reduceMotion || failed || paused)) { timeline in
                let time = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate
                Canvas { context, size in
                    let radius = size.width / 2
                    let center = CGPoint(x: radius, y: radius)
                    let orb = Path(ellipseIn: CGRect(origin: .zero, size: size))
                    context.fill(orb, with: .radialGradient(
                        Gradient(colors: [accent, accent.opacity(0.82), Color(red: 0.035, green: 0.05, blue: 0.10)]),
                        center: CGPoint(x: radius * 0.69, y: radius * 0.64), startRadius: 0, endRadius: radius * 1.61
                    ))
                    for band in 0..<3 {
                        let offset = Double(band) * 2.1
                        let highlight = CGPoint(x: center.x + sin(time * 0.74 + offset) * radius * 0.68,
                                                y: center.y + cos(time * 0.53 + offset) * radius * 0.56)
                        context.fill(orb, with: .radialGradient(
                            Gradient(colors: [.white.opacity(0.36 + activity * 0.20), accent.opacity(0.32), .clear]),
                            center: highlight, startRadius: 0, endRadius: radius * (0.73 + activity * 0.18)
                        ))
                    }
                }
            }
            .frame(width: 90, height: 90)
            .opacity(failed || paused ? 0.42 : 1)
            .accessibilityLabel(coordinator.currentPersonality.name)
            .accessibilityValue(coordinator.phase.rawValue)
            if failed || paused {
                Text(failed ? "Não foi possível continuar a conversa." : "Voz pausada enquanto o Mac recupera recursos.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

struct WisdLiveComposerControls: View {
    @ObservedObject var coordinator: WisdLiveCoordinator
    @ObservedObject var audio: WisdLiveAudioEngine

    var body: some View {
        HStack(spacing: 6) {
            Button {
                audio.setPlaybackEnabled(!audio.playbackEnabled)
            } label: {
                Image(systemName: audio.playbackEnabled ? "speaker.wave.2" : "speaker.slash")
                    .frame(width: 32, height: 32)
            }
            .accessibilityLabel(audio.playbackEnabled ? "Silenciar alto-falante" : "Ativar alto-falante")

            Button {
                coordinator.toggleMicrophone()
            } label: {
                Image(systemName: audio.isMuted ? "mic.slash" : "mic")
                    .frame(width: 32, height: 32)
            }
            .accessibilityLabel(audio.isMuted ? "Ativar microfone" : "Silenciar microfone")

            Button(action: coordinator.dismissSession) {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .bold))
                    .frame(width: 32, height: 32)
                    .foregroundStyle(.white)
                    .background(WisdTheme.accent, in: Circle())
            }
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel("Encerrar conversa por voz")
        }
        .buttonStyle(.plain)
    }
}
