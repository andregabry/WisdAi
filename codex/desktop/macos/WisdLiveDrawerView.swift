import SwiftUI

/// Slide-out real-time conversational interface for WisdAI Live (JARVIS / ULTRON) over Apple Silicon MLX.
struct WisdLiveDrawerView: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var coordinator: WisdLiveCoordinator
    @ObservedObject var workspace: Workspace
    @Binding var isPresented: Bool
    var width: CGFloat = 390

    @State private var textDraft = ""
    @State private var showEngineOptions = false

    private var phaseColor: Color {
        switch coordinator.phase {
        case .idle: return DesktopStyle.muted
        case .loadingEngine: return WisdTheme.warning
        case .listening, .speaking: return WisdTheme.success
        case .processing, .executingTask: return WisdTheme.iconAccent
        case .pausedResourceLimit, .error: return WisdTheme.danger
        }
    }

    private var activeTaskCount: Int {
        workspace.executionEventBus.snapshotsByConversation.values.filter {
            $0.status == "running" || $0.status == "queued" || $0.status == "waiting_approval"
        }.count
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().overlay(WisdTheme.divider(scheme))
            hardwareTelemetryBar
            Divider().overlay(WisdTheme.divider(scheme))

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        voiceOrbAndControls
                        if let banner = coordinator.statusBanner ?? coordinator.audioEngine.lastAudioError {
                            noticeCard(banner)
                        }
                        coreStatusSummaryCard
                        engineConfigSection
                        transcriptSection
                        Color.clear.frame(height: 1).id("wisdLiveTranscriptBottom")
                    }
                    .padding(14)
                }
                .onChange(of: coordinator.transcript.count) {
                    withAnimation(.easeOut(duration: 0.16)) {
                        proxy.scrollTo("wisdLiveTranscriptBottom", anchor: .bottom)
                    }
                }
            }

            Divider().overlay(WisdTheme.divider(scheme))
            composerFooter
        }
        .frame(width: width)
        .frame(maxHeight: .infinity)
        .background(DesktopStyle.rail)
        .foregroundStyle(DesktopStyle.ink)
    }

    private var headerBar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: coordinator.currentPersonality.avatarSymbol)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(WisdTheme.iconAccent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("WisdAI Live")
                        .font(.system(size: 13.5, weight: .semibold))
                    HStack(spacing: 5) {
                        Circle()
                            .fill(phaseColor)
                            .frame(width: 6, height: 6)
                        Text(coordinator.phase.rawValue)
                            .font(.system(size: 11))
                            .foregroundStyle(DesktopStyle.muted)
                    }
                }
                Spacer()
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) { isPresented = false }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(DesktopStyle.muted)
                        .frame(width: 26, height: 26)
                        .modifier(DesktopHover(radius: 13))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Fechar WisdAI Live")
            }

            HStack(spacing: 6) {
                ForEach(WisdLivePersonalityProfile.allBuiltIn) { profile in
                    let selected = coordinator.selectedPersonalityID == profile.id
                    Button {
                        coordinator.switchPersonality(to: profile.id)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: profile.avatarSymbol)
                                .font(.system(size: 11))
                            Text(profile.name)
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .frame(maxWidth: .infinity)
                        .foregroundStyle(selected ? .white : DesktopStyle.muted)
                        .background(
                            selected ? WisdTheme.accent : DesktopStyle.surface,
                            in: Capsule()
                        )
                        .overlay(
                            Capsule().strokeBorder(selected ? WisdTheme.iconAccent.opacity(0.6) : DesktopStyle.line)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private var hardwareTelemetryBar: some View {
        let snap = coordinator.hardwareSnapshot
        let metrics = coordinator.audioEngine.latencyMetrics
        return HStack(spacing: 8) {
            Label("\(snap.tier.rawValue) · \(Int(snap.physicalRAMGB.rounded())) GB", systemImage: "cpu")
                .lineLimit(1)
            Spacer()
            if coordinator.peakMetalMB > 0 {
                Text(String(format: "%.0f MB Metal", coordinator.peakMetalMB))
                    .foregroundStyle(WisdTheme.softAccentText)
            } else {
                Text("Pressão: \(snap.memoryPressureLevel)")
            }
            if metrics.inferenceTtfaP50Ms > 0 {
                Text(String(format: "· TTFA %.0f ms", metrics.inferenceTtfaP50Ms))
                    .foregroundStyle(WisdTheme.success)
            }
        }
        .font(.system(size: 10.5, design: .monospaced))
        .foregroundStyle(DesktopStyle.muted)
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(DesktopStyle.surface.opacity(0.45))
    }

    private var voiceOrbAndControls: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                waveformBars(
                    level: max(coordinator.audioEngine.micLevelRMS, coordinator.audioEngine.speakerLevelRMS),
                    color: coordinator.phase == .speaking ? WisdTheme.iconAccent : WisdTheme.success
                )
                VStack(alignment: .leading, spacing: 3) {
                    Text(coordinator.currentPersonality.subtitle)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(DesktopStyle.ink)
                        .lineLimit(2)
                    HStack(spacing: 6) {
                        Text(coordinator.audioEngine.isVPIOActive ? "AEC hardware ativo" : "Full-duplex local")
                            .font(.system(size: 10.5))
                            .foregroundStyle(DesktopStyle.muted)
                        if coordinator.audioEngine.latencyMetrics.bargeInLastMs > 0 {
                            Text(String(format: "· Corte %.1f ms", coordinator.audioEngine.latencyMetrics.bargeInLastMs))
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(WisdTheme.muted(scheme))
                        }
                    }
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 8) {
                Button {
                    Task {
                        if coordinator.isSessionActive {
                            coordinator.stopLiveSession()
                        } else {
                            await coordinator.startLiveSession()
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: coordinator.isSessionActive ? "stop.circle.fill" : "waveform")
                        Text(coordinator.isSessionActive ? "Encerrar Voz" : "Iniciar Voz Local")
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .foregroundStyle(.white)
                    .background(coordinator.isSessionActive ? WisdTheme.danger : WisdTheme.accent, in: Capsule())
                }
                .buttonStyle(.plain)

                iconToggleButton(
                    icon: coordinator.audioEngine.isMuted ? "mic.slash.fill" : "mic.fill",
                    active: coordinator.audioEngine.isMuted,
                    activeColor: WisdTheme.warning,
                    help: coordinator.audioEngine.isMuted ? "Ativar microfone" : "Silenciar microfone"
                ) {
                    coordinator.audioEngine.setMuted(!coordinator.audioEngine.isMuted)
                }

                iconToggleButton(
                    icon: coordinator.audioEngine.playbackEnabled ? "speaker.wave.2.fill" : "speaker.slash.fill",
                    active: !coordinator.audioEngine.playbackEnabled,
                    activeColor: WisdTheme.warning,
                    help: coordinator.audioEngine.playbackEnabled ? "Silenciar resposta" : "Reativar áudio"
                ) {
                    coordinator.audioEngine.setPlaybackEnabled(!coordinator.audioEngine.playbackEnabled)
                }

                if coordinator.phase == .speaking {
                    iconToggleButton(
                        icon: "hand.raised.fill",
                        active: true,
                        activeColor: WisdTheme.iconAccent,
                        help: "Interromper fala agora"
                    ) {
                        _ = coordinator.audioEngine.abortPlaybackForBargeIn()
                    }
                }
            }
        }
        .padding(12)
        .background(DesktopStyle.surface.opacity(0.65), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(DesktopStyle.line))
    }

    private func waveformBars(level: Float, color: Color) -> some View {
        let clamped = coordinator.isSessionActive ? min(1.0, max(0.08, Double(level) * 10.0)) : 0.08
        let scales = [0.45, 0.82, 1.0, 0.72, 0.5]
        return HStack(spacing: 3) {
            ForEach(0..<scales.count, id: \.self) { idx in
                Capsule()
                    .fill(coordinator.isSessionActive ? color : DesktopStyle.muted.opacity(0.45))
                    .frame(width: 4, height: max(6, CGFloat(34.0 * clamped * scales[idx])))
            }
        }
        .frame(width: 34, height: 36)
        .animation(.easeOut(duration: 0.09), value: clamped)
    }

    private func iconToggleButton(
        icon: String,
        active: Bool,
        activeColor: Color,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(active ? activeColor : DesktopStyle.muted)
                .frame(width: 34, height: 34)
                .background(active ? activeColor.opacity(0.16) : DesktopStyle.surface, in: Circle())
                .overlay(Circle().strokeBorder(DesktopStyle.line))
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func noticeCard(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12))
                .foregroundStyle(WisdTheme.warning)
                .padding(.top, 2)
            Text(message)
                .font(.system(size: 11.5))
                .foregroundStyle(DesktopStyle.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WisdTheme.warning.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(WisdTheme.warning.opacity(0.35)))
    }

    private var coreStatusSummaryCard: some View {
        HStack(spacing: 8) {
            Image(systemName: "link")
                .font(.system(size: 11))
                .foregroundStyle(WisdTheme.iconAccent)
            VStack(alignment: .leading, spacing: 2) {
                Text(workspace.project?.lastPathComponent ?? "Sem projeto selecionado")
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
                Text("\(activeTaskCount) tarefa(s) ativa(s) · \(workspace.pendingApprovals.count) aprovação(ões)")
                    .font(.system(size: 10.5))
                    .foregroundStyle(DesktopStyle.muted)
            }
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(DesktopStyle.surface.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(DesktopStyle.line))
    }

    private var engineConfigSection: some View {
        DisclosureGroup(isExpanded: $showEngineOptions) {
            VStack(alignment: .leading, spacing: 10) {
                Picker("Motor MLX", selection: $coordinator.selectedEngine) {
                    ForEach(WisdLiveEngineKind.allCases) { eng in
                        Text(eng.displayName).tag(eng)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)

                if let report = coordinator.compatibilityReport(for: coordinator.selectedEngine) {
                    compatibilityBadge(for: report)
                }

                Picker("Idioma", selection: $coordinator.selectedLanguage) {
                    ForEach(WisdLiveLanguage.allCases) { lang in
                        Text(lang.displayName).tag(lang)
                    }
                }
                .pickerStyle(.segmented)

                Toggle("Persistir transcrições localmente", isOn: $coordinator.privacyPolicy.persistTranscripts)
                    .font(.system(size: 11.5))
                Toggle("Modo local estrito (nunca enviar áudio à nuvem)", isOn: Binding(
                    get: { !coordinator.privacyPolicy.allowCloudEscalation },
                    set: { coordinator.privacyPolicy.allowCloudEscalation = !$0 }
                ))
                .font(.system(size: 11.5))
            }
            .padding(.top, 8)
        } label: {
            Text("Motor MLX, Idioma & Privacidade")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(DesktopStyle.muted)
        }
        .padding(10)
        .background(DesktopStyle.surface.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(DesktopStyle.line))
    }

    @ViewBuilder
    private func compatibilityBadge(for report: WisdLiveEngineCompatibilityReport) -> some View {
        switch report.state {
        case .compatible:
            Label("Compatível com este Mac (\(report.engine.quantizationLabel))", systemImage: "checkmark.circle.fill")
                .font(.system(size: 11))
                .foregroundStyle(WisdTheme.success)
        case .warning(let reason):
            Label(reason, systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundStyle(WisdTheme.warning)
        case .incompatible(let reason, _):
            Label(reason, systemImage: "xmark.octagon.fill")
                .font(.system(size: 11))
                .foregroundStyle(WisdTheme.danger)
        }
    }

    private var transcriptSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Conversa em tempo real")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(DesktopStyle.muted)
                Spacer()
                if !coordinator.transcript.isEmpty {
                    Button("Limpar") {
                        coordinator.clearTranscriptHistory()
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(DesktopStyle.muted)
                    .buttonStyle(.plain)
                }
            }

            if coordinator.transcript.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "waveform.and.mic")
                        .font(.system(size: 22))
                        .foregroundStyle(DesktopStyle.muted.opacity(0.7))
                    Text("Inicie a sessão de voz ou envie uma instrução abaixo. Todas as ações usam o WisdAI Core.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(DesktopStyle.muted)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 22)
            } else {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(coordinator.transcript) { item in
                        transcriptBubble(item)
                    }
                }
            }
        }
    }

    private func transcriptBubble(_ item: WisdLiveTranscriptItem) -> some View {
        let isUser = item.role == "Você"
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(item.role)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(isUser ? WisdTheme.softAccentText : WisdTheme.success)
                if let state = item.taskState {
                    Text(state.rawValue)
                        .font(.system(size: 9.5, weight: .semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(WisdTheme.accent.opacity(0.18), in: Capsule())
                        .foregroundStyle(WisdTheme.softAccentText)
                }
                Spacer()
                Text(item.timestamp.formatted(date: .omitted, time: .shortened))
                    .font(.system(size: 10))
                    .foregroundStyle(DesktopStyle.muted)
            }
            Text(item.text)
                .font(.system(size: 12.5))
                .foregroundStyle(DesktopStyle.ink)
                .textSelection(.enabled)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            isUser ? WisdTheme.accent.opacity(0.10) : DesktopStyle.surface.opacity(0.75),
            in: RoundedRectangle(cornerRadius: 10)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10).strokeBorder(DesktopStyle.line.opacity(0.7))
        )
    }

    private var composerFooter: some View {
        HStack(spacing: 8) {
            TextField("Falar por texto com \(coordinator.currentPersonality.name)…", text: $textDraft)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(DesktopStyle.surface, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(DesktopStyle.line))
                .onSubmit(submitTextTurn)

            Button(action: submitTextTurn) {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(
                        textDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            ? DesktopStyle.muted
                            : WisdTheme.accent
                    )
            }
            .buttonStyle(.plain)
            .disabled(textDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(12)
    }

    private func submitTextTurn() {
        let trimmed = textDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        textDraft = ""
        coordinator.submitSimulatedUtteranceText(trimmed)
    }
}
