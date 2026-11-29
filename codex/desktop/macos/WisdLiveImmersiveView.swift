import SwiftUI

struct WisdLiveImmersiveView: View {
    @ObservedObject var coordinator: WisdLiveCoordinator
    @ObservedObject var audio: WisdLiveAudioEngine
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var activity: Double {
        switch coordinator.phase {
        case .listening: return min(1, Double(audio.micLevelRMS) * 7)
        case .speaking: return min(1, Double(audio.speakerLevelRMS) * 5)
        default: return 0
        }
    }

    private var accent: Color {
        coordinator.currentPersonality.id == WisdLivePersonalityProfile.ultron.id
            ? Color(red: 1, green: 0.25, blue: 0.12)
            : Color(red: 0.20, green: 0.73, blue: 1)
    }

    private var recoveryMessage: String? {
        switch coordinator.phase {
        case .error: return "Não foi possível iniciar ou continuar a conversa."
        case .pausedResourceLimit: return "A conversa foi pausada. O app tentará retomar quando o Mac estiver pronto."
        default: return nil
        }
    }

    var body: some View {
        GeometryReader { geometry in
            let diameter = min(geometry.size.width, geometry.size.height) * 0.51
            ZStack {
                Color(red: 0.026, green: 0.03, blue: 0.039)
                TimelineView(.animation(minimumInterval: 1.0 / 24, paused: reduceMotion)) { timeline in
                    sphere(diameter: diameter, time: reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate)
                }
                .accessibilityLabel(coordinator.currentPersonality.name)
                .accessibilityValue(coordinator.phase.rawValue)

                VStack(spacing: 16) {
                    Spacer()
                    if let recoveryMessage {
                        Text(recoveryMessage)
                            .font(.callout)
                            .foregroundStyle(.white.opacity(0.82))
                            .multilineTextAlignment(.center)
                    }
                    Button(action: coordinator.dismissSession) {
                        Image(systemName: "xmark")
                            .font(.system(size: 17, weight: .semibold))
                            .frame(width: 48, height: 48)
                            .background(.white.opacity(0.12), in: Circle())
                    }
                    .foregroundStyle(.white)
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel("Encerrar conversa por voz")
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 30)
            }
        }
    }

    private func sphere(diameter: CGFloat, time: Double) -> some View {
        let phase = coordinator.phase
        let dimmed = phase == .error || phase == .pausedResourceLimit
        let forming = phase == .loadingEngine
        let thinking = phase == .processing || phase == .executingTask
        let energy = activity
        return Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let radius = diameter * (forming ? 0.39 : 0.46) * (1 + 0.065 * energy)
            let contour = Path { path in
                for step in 0...96 {
                    let angle = Double(step) / 96 * 2 * .pi
                    let ripple = sin(angle * 3 + time * 0.66) * 0.038
                        + cos(angle * 5 - time * 0.43) * (0.018 + energy * 0.022)
                    let r = radius * (1 + ripple)
                    let point = CGPoint(x: center.x + cos(angle) * r, y: center.y + sin(angle) * r)
                    if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
                }
                path.closeSubpath()
            }
            let halo = Path(ellipseIn: CGRect(x: center.x - radius * 1.38, y: center.y - radius * 1.38,
                                              width: radius * 2.76, height: radius * 2.76))
            context.fill(halo, with: .radialGradient(
                Gradient(colors: [accent.opacity(0.21 + 0.13 * energy), .clear]),
                center: center, startRadius: radius * 0.48, endRadius: radius * 1.38
            ))
            context.fill(contour, with: .radialGradient(
                Gradient(colors: [accent, accent.opacity(0.55), Color(red: 0.025, green: 0.04, blue: 0.10)]),
                center: CGPoint(x: center.x - radius * 0.20, y: center.y - radius * 0.28),
                startRadius: 0, endRadius: radius * (thinking ? 0.94 : 1.38)
            ))
            var interior = context
            interior.clip(to: contour)
            for band in 0..<4 {
                let offset = Double(band) * 1.55
                let highlight = CGPoint(
                    x: center.x + sin(time * 0.46 + offset) * radius * 0.61,
                    y: center.y + cos(time * 0.33 + offset) * radius * 0.57
                )
                interior.fill(contour, with: .radialGradient(
                    Gradient(colors: [.white.opacity(0.19 + energy * 0.17), accent.opacity(0.13), .clear]),
                    center: highlight, startRadius: 0, endRadius: radius * 0.77
                ))
            }
        }
        .frame(width: diameter * 1.4, height: diameter * 1.4)
        .opacity(dimmed ? 0.32 : 1)
        .scaleEffect(forming ? 0.89 : 1)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: phase)
    }
}
