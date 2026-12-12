import AppKit
import SwiftUI

struct DesktopSettings: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var workspace: Workspace
    @ObservedObject var local: DesktopLocalData
    @ObservedObject var liveCoordinator: WisdLiveCoordinator
    @Binding var selection: String
    @Binding var page: DesktopPage
    @State private var search = ""
    @State private var archived: [Conversation] = []
    @State private var archiveNotice: String?
    @State private var showAccountEditor = false
    @State private var editingAccount: AIAccount?
    @State private var removingAccount: AIAccount?
    @State private var accountMenuTargetID: UUID? = nil
    @AppStorage("wisdcode.appearance") private var appearance = "dark"
    @State private var apiKeys: [String: String] = [:]
    @State private var savedKeyStatus: [String: Bool] = [:]
    @State private var testingProvider: String? = nil
    @State private var nvidiaCatalog: [String] = []
    @State private var testResults: [String: (success: Bool, message: String)] = [:]

    private let groups: [(String, [(String, String)])] = [
        ("Perfil", [
            ("Perfil", "person.crop.circle")
        ]),
        ("Acesso e IA", [
            ("Contas", "person.2.crop.square.stack"),
            ("Chaves de API", "key"),
            ("Uso", "gauge.with.dots.needle.50percent"),
            ("WisdAI Live", "waveform.circle")
        ]),
        ("App", [("Geral", "gearshape"), ("Notificações", "bell"), ("Teclado", "command")]),
        ("Dados e privacidade", [("Chats arquivados", "archivebox"), ("Armazenamento", "folder"), ("Controles de dados", "shield")]),
        ("Integrações e Código", [("Plugins", "puzzlepiece.extension"), ("Revisão de código", "arrow.triangle.branch")])
    ]

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    BrandLogoView(height: 24)
                    Spacer()
                }.padding(.horizontal, 8).padding(.top, 8)
                DesktopSearchField(title: "Pesquisar", text: $search).padding(.horizontal, 4)
                ScrollView {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(groups, id: \.0) { group in
                            let items = group.1.filter { search.isEmpty || $0.0.localizedCaseInsensitiveContains(search) }
                            if !items.isEmpty {
                                Text(group.0).foregroundStyle(DesktopStyle.muted).font(.system(size: 12))
                                    .padding(.horizontal, 12).padding(.top, 17).padding(.bottom, 8)
                                ForEach(items, id: \.0) { item in
                                    Button { selection = item.0 } label: {
                                        Label(item.0, systemImage: item.1).frame(maxWidth: .infinity, alignment: .leading)
                                            .padding(.horizontal, 12).frame(height: 35)
                                            .modifier(DesktopHover(selected: selection == item.0))
                                    }
                                }
                            }
                        }
                    }.padding(.horizontal, 4).padding(.bottom, 20)
                }.scrollIndicators(.hidden)
            }.padding(12).frame(width: 230)
            Rectangle().fill(DesktopStyle.line).frame(width: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    Text(selection).font(.system(size: 28, weight: .medium))
                    settingsContent
                }.frame(maxWidth: 700, alignment: .leading).padding(32).frame(maxWidth: .infinity)
            }
        }
        .background(DesktopStyle.canvas)
        .foregroundStyle(DesktopStyle.ink)
        .buttonStyle(.plain)
        .overlay(alignment: .topTrailing) {
            Button { page = .chat } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(DesktopStyle.muted)
                    .frame(width: 32, height: 32)
                    .modifier(DesktopHover(radius: 16))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Fechar configurações")
            .help("Fechar configurações")
            .keyboardShortcut(.cancelAction)
            .padding(12)
        }
        .sheet(isPresented: $showAccountEditor) {
            AddAccountModalView(workspace: workspace, existingAccount: editingAccount) { account in
                local.addAccount(account)
                showAccountEditor = false
                editingAccount = nil
            } onCancel: {
                showAccountEditor = false
                editingAccount = nil
            }
            .id(editingAccount?.id.uuidString ?? "new-account")
            .presentationBackground(.clear)
        }
        .sheet(item: $removingAccount) { account in
            WisdModalShell(
                title: "Remover perfil local?",
                subtitle: "\(account.name) · \(account.provider.displayName)",
                statusColor: WisdTheme.danger,
                width: 430,
                onClose: { removingAccount = nil },
                footer: {
                    HStack(spacing: 10) {
                        Spacer()
                        WisdSecondaryButton("Cancelar") { removingAccount = nil }
                        Button {
                            do { try AccountKeychain.delete(accountID: account.id); local.deleteAccount(account) }
                            catch { workspace.error = error.localizedDescription }
                            removingAccount = nil
                        } label: {
                            Text("Remover")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 8)
                                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(WisdTheme.danger))
                        }
                        .buttonStyle(.plain)
                    }
                }
            ) {
                Text("Remover \"\(account.name)\" e sua chave de API salva neste app? As conversas salvas e o login da CLI oficial serão preservados.")
                    .font(.system(size: 13))
                    .foregroundStyle(WisdTheme.ink(scheme))
            }
            .presentationBackground(.clear)
        }
        .onAppear { if workspace.ready { workspace.refreshAccount() } }
        .onChange(of: selection, initial: true) { if selection == "Chats arquivados" { loadArchive() } }
        .onChange(of: workspace.accountIdentity) { archived = []; if selection == "Chats arquivados" { loadArchive() } }
    }

    @ViewBuilder private var settingsContent: some View {
        switch selection {
        case "Perfil", "Aparência", "Personalização":
            profilePanel
        case "Contas", "Conta", "Segurança e login":
            accountPanel
        case "Chaves de API":
            apiKeysPanel
        case "Geral":
            settingsCard {
                settingsRow("Aplicativo", value: "WisdAI \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")")
                Divider().padding(.vertical, 12)
                settingsRow("Idioma", value: "Português")
                Divider().padding(.vertical, 12)
                settingsRow("Execução", value: "Neste computador")
            }
            Button("Escolher pasta do projeto", systemImage: "folder", action: workspace.chooseProject).disabled(workspace.busy)
        case "Notificações":
            settingsCard {
                Toggle("Notificações de conclusão de tarefas", isOn: .constant(true)).toggleStyle(.switch)
                Divider().padding(.vertical, 12)
                Toggle("Alertas de limite de tokens da conta", isOn: .constant(true)).toggleStyle(.switch)
            }
        case "Uso":
            settingsCard { UsageDetails(workspace: workspace) }
            Button("Ver detalhes de uso") { page = .usage }.buttonStyle(.bordered)
        case "WisdAI Live":
            wisdLiveSettingsPanel
        case "Plugins":
            Text("Conecte ferramentas e gerencie as habilidades disponíveis para o agente.").foregroundStyle(DesktopStyle.muted)
            Button("Abrir plugins") { page = .plugins }.buttonStyle(.bordered)
        case "Armazenamento":
            settingsCard {
                settingsRow("Biblioteca local", value: "\(local.library.count) itens")
                Divider().padding(.vertical, 12)
                settingsRow("Tarefas locais", value: "\(local.tasks.count) tarefas")
                Divider().padding(.vertical, 12)
                settingsRow("Projetos salvos", value: "\(local.projectPaths.count) projetos")
            }
            Button("Abrir biblioteca") { page = .library }.buttonStyle(.bordered)
        case "Teclado":
            settingsCard {
                settingsRow("Novo chat", value: "⌘ N")
                Divider().padding(.vertical, 12)
                settingsRow("Pesquisar chats", value: "⌘ K")
                Divider().padding(.vertical, 12)
                settingsRow("Enviar mensagem", value: "Enter")
            }
        case "Revisão de código":
            Text("Revise as alterações do projeto escolhido com o modelo conectado.").foregroundStyle(DesktopStyle.muted)
            Button("Revisar alterações", systemImage: "arrow.triangle.branch") { page = .chat; workspace.reviewChanges() }
                .buttonStyle(.bordered).disabled(workspace.project == nil || !workspace.ready || workspace.busy)
        case "Controles de dados":
            settingsCard {
                Text("O histórico das conversas é gerenciado pelo motor Codex. A biblioteca, as tarefas e os favoritos são salvos neste Mac.")
                    .foregroundStyle(DesktopStyle.muted)
            }
        case "Chats arquivados":
            if let archiveNotice { Text(archiveNotice).foregroundStyle(DesktopStyle.muted) }
            if archived.isEmpty { Text("Nenhum chat arquivado disponível.").foregroundStyle(DesktopStyle.muted) }
            ForEach(archived) { thread in
                settingsCard {
                    HStack {
                        Text(thread.title).lineLimit(2)
                        Spacer()
                        Button("Restaurar") {
                            workspace.request("thread/unarchive", ["threadId": thread.id]) { response in
                                if workspace.accept(response) != nil { loadArchive(); workspace.refresh() }
                            }
                        }.disabled(workspace.busy || workspace.accountBusy)
                    }
                }
            }
        case "Ajuda":
            Text("WisdAI para macOS").font(.title3)
            Text("Abra um projeto, conecte uma conta e inicie uma conversa.").foregroundStyle(DesktopStyle.muted)
        default:
            VStack(spacing: 16) {
                Image(systemName: "slider.horizontal.3").font(.system(size: 32)).foregroundStyle(DesktopStyle.muted)
                Text("\(selection) está integrado ao WisdAI.")
                    .foregroundStyle(DesktopStyle.muted).multilineTextAlignment(.center)
            }.frame(maxWidth: .infinity).padding(.vertical, 80)
        }
    }

    private var profilePanel: some View {
        VStack(alignment: .leading, spacing: 24) {
            // Perfil do Usuário
            settingsCard {
                HStack(spacing: 16) {
                    Image(systemName: "person.crop.circle.fill")
                        .font(.system(size: 44))
                        .foregroundStyle(DesktopStyle.accent)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(workspace.account.isEmpty ? "Usuário WisdAI" : workspace.account)
                            .font(.system(size: 16, weight: .semibold))
                        Text(workspace.plan?.capitalized ?? "Plano Local")
                            .font(.system(size: 13))
                            .foregroundStyle(DesktopStyle.muted)
                    }
                    Spacer()
                    Button("Sair", role: .destructive) { workspace.logout() }
                        .buttonStyle(.bordered)
                        .disabled(workspace.busy || workspace.accountBusy)
                }
            }

            // Aparência e Tema
            VStack(alignment: .leading, spacing: 12) {
                Text("Aparência").font(.system(size: 17, weight: .medium))
                Text("Escolha as cores e o tema de visualização do WisdAI.").foregroundStyle(DesktopStyle.muted).font(.system(size: 13))

                settingsCard {
                    HStack {
                        Text("Modo")
                        Spacer()
                        Picker("Tema", selection: $appearance) {
                            Text("Sistema").tag("system")
                            Text("Claro").tag("light")
                            Text("Escuro").tag("dark")
                        }.pickerStyle(.segmented).labelsHidden().frame(width: 270)
                    }
                }

                HStack(spacing: 16) {
                    themePreview("Claro", dark: false)
                    themePreview("Escuro", dark: true)
                }
            }

            // Personalização e Agente
            VStack(alignment: .leading, spacing: 12) {
                Text("Personalização").font(.system(size: 17, weight: .medium))
                Text("As instruções do projeto e as habilidades instaladas orientam o agente.").foregroundStyle(DesktopStyle.muted).font(.system(size: 13))
                Button("Gerenciar habilidades", systemImage: "sparkles") { page = .skills }.buttonStyle(.bordered)
            }
        }
    }

    private var accountPanel: some View {
        VStack(alignment: .leading, spacing: 22) {
            if let notice = local.credentialMigrationNotice { Text(notice).foregroundStyle(.orange) }

            // Segurança e Continuidade de Tarefas
            VStack(alignment: .leading, spacing: 10) {
                Text("Segurança e Execução").font(.system(size: 17, weight: .medium))
                settingsCard {
                    Toggle("Continuar automaticamente ao atingir limite", isOn: $workspace.automaticFallback).toggleStyle(.switch)
                    Text("Usa modelos da conta ativa e outras sessões conectadas. Preserva o mesmo chat e suas permissões. Se uma conta atingir o limite de tokens, o WisdAI alterna de forma inteligente para os próximos modelos disponíveis sem interromper o fluxo de trabalho.")
                        .font(.system(size: 12)).foregroundStyle(DesktopStyle.muted)
                    Divider().padding(.vertical, 12)
                    settingsRow("Criptografia", value: "macOS Keychain (Hardware Enclave)")
                    Divider().padding(.vertical, 12)
                    settingsRow("Sessão ativa", value: workspace.account)
                    Divider().padding(.vertical, 12)
                    settingsRow("Plano", value: workspace.plan?.capitalized ?? "Não informado")
                }
            }

            // Gerenciamento de Contas de IA
            HStack {
                Text("Contas de IA").font(.system(size: 17, weight: .medium))
                Spacer()
                Button("Adicionar conta", systemImage: "plus") { editingAccount = nil; showAccountEditor = true }.buttonStyle(.bordered)
            }
            Text("Mantenha várias contas do mesmo provedor e selecione a sessão que executa o trabalho.").foregroundStyle(DesktopStyle.muted).font(.system(size: 13))

            ForEach(AIProvider.allCases.filter { provider in local.aiAccounts.contains { $0.provider == provider } }) { provider in
                Text(provider.displayName).font(.system(size: 13, weight: .semibold)).foregroundStyle(DesktopStyle.muted)
                ForEach(local.visibleAccounts.filter { $0.provider == provider }) { account in
                    let snap = workspace.quotaStore.accountSnapshot(for: account.id)
                    let avail = snap?.availability ?? (account.hasAvailableModels ? .unknown : .exhausted)
                    settingsCard {
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: provider.iconName).font(.system(size: 20))
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 8) {
                                    Text(account.name).font(.system(size: 14, weight: .semibold))
                                    if avail == .exhausted {
                                        let reset = snap?.nextResetAt.map { " · renova \($0.formatted(date: .omitted, time: .shortened))" } ?? ""
                                        Text("Esgotado\(reset)")
                                            .font(.system(size: 10.5, weight: .semibold))
                                            .foregroundStyle(.red)
                                            .padding(.horizontal, 6).padding(.vertical, 2)
                                            .background(Color.red.opacity(0.14), in: Capsule())
                                    } else if let rem = snap?.remainingPercent {
                                        Text("\(rem)% livre")
                                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                            .foregroundStyle(avail == .nearLimit ? .orange : .green)
                                            .padding(.horizontal, 6).padding(.vertical, 2)
                                            .background((avail == .nearLimit ? Color.orange : Color.green).opacity(0.14), in: Capsule())
                                    }
                                }
                                Text(account.connectionLabel).font(.system(size: 12)).foregroundStyle(DesktopStyle.muted)
                                if let source = account.catalogSource { Text(source).font(.system(size: 11)).foregroundStyle(DesktopStyle.muted) }
                                if let date = account.modelsUpdatedAt {
                                    let tokNote = (snap?.totalTokensConsumed ?? 0) > 0 ? " · \(snap!.totalTokensConsumed.formatted()) tok nesta sessão" : ""
                                    Text("\(account.models.count) modelos · atualizado \(date.formatted(date: .abbreviated, time: .shortened))\(tokNote)")
                                        .font(.system(size: 11)).foregroundStyle(DesktopStyle.muted)
                                } else { Text("Modelos ainda não consultados nesta conta").font(.system(size: 11)).foregroundStyle(DesktopStyle.muted) }
                            }
                            Spacer()
                            if account.isActive && account.supportsExecution { Text("Ativa").foregroundStyle(.green) }
                            else if account.supportsExecution {
                                Button("Usar") { workspace.activateAccount(account) }.buttonStyle(.bordered)
                                    .disabled(!workspace.activeTasks.isEmpty || workspace.accountBusy)
                            }
                            Button {
                                accountMenuTargetID = account.id
                            } label: {
                                accountMenuIcon
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Ações da conta \(account.name)")
                            .popover(
                                isPresented: Binding(
                                    get: { accountMenuTargetID == account.id },
                                    set: { if !$0 && accountMenuTargetID == account.id { accountMenuTargetID = nil } }
                                ),
                                arrowEdge: .bottom
                            ) {
                                WisdPopoverShell(
                                    title: account.name,
                                    subtitle: account.provider.displayName,
                                    statusColor: avail == .exhausted ? WisdTheme.danger : WisdTheme.success,
                                    width: 280
                                ) {
                                    VStack(alignment: .leading, spacing: 0) {
                                        WisdPopoverSection {
                                            VStack(spacing: 2) {
                                                WisdSelectableRow(icon: "arrow.triangle.2.circlepath", title: "Carregar / Atualizar modelos") {
                                                    accountMenuTargetID = nil
                                                    editingAccount = account
                                                    showAccountEditor = true
                                                }
                                                WisdSelectableRow(icon: "gauge.with.dots.needle.50percent", title: "Sincronizar cota em memória") {
                                                    accountMenuTargetID = nil
                                                    Task { await workspace.refreshAllQuotasNow(force: true) }
                                                }
                                                if avail == .exhausted || !account.exhaustedModelIndices.isEmpty {
                                                    WisdSelectableRow(icon: "lock.open", iconColor: WisdTheme.warning, title: "Liberar bloqueio de limite") {
                                                        accountMenuTargetID = nil
                                                        workspace.quotaStore.clearLimits(accountID: account.id)
                                                        if var updated = local.aiAccounts.first(where: { $0.id == account.id }) {
                                                            updated.resetExhaustedModels()
                                                            local.addAccount(updated)
                                                        }
                                                    }
                                                }
                                                WisdSelectableRow(icon: "pencil", title: "Editar configuração") {
                                                    accountMenuTargetID = nil
                                                    editingAccount = account
                                                    showAccountEditor = true
                                                }
                                                if !account.isActive {
                                                    WisdSelectableRow(icon: "checkmark.circle", title: "Ativar conta") {
                                                        accountMenuTargetID = nil
                                                        workspace.activateAccount(account)
                                                    }
                                                }
                                            }
                                            .padding(.horizontal, 10)
                                            .padding(.top, 8)
                                        }

                                        Rectangle().fill(WisdTheme.divider(scheme)).frame(height: 1)

                                        WisdPopoverSection {
                                            VStack(spacing: 2) {
                                                WisdSelectableRow(icon: "trash", iconColor: WisdTheme.danger, title: "Remover perfil local") {
                                                    accountMenuTargetID = nil
                                                    removingAccount = account
                                                }
                                            }
                                            .padding(.horizontal, 10)
                                            .padding(.top, 8)
                                        }
                                    }
                                }
                                .presentationBackground(.clear)
                            }
                        }
                    }
                }
            }
            if local.aiAccounts.isEmpty { Text("Adicione uma conta para começar.").foregroundStyle(DesktopStyle.muted) }
            HStack(spacing: 10) {
                Button("Atualizar sessões", systemImage: "arrow.clockwise", action: workspace.refreshAccount).disabled(!workspace.ready || workspace.accountBusy)
                Button("Sincronizar limites agora", systemImage: "gauge.with.dots.needle.50percent") {
                    Task { await workspace.refreshAllQuotasNow(force: true) }
                }.disabled(workspace.quotaStore.isRefreshing)
            }
        }
    }

    private var apiKeysPanel: some View {
        VStack(alignment: .leading, spacing: 20) {
            settingsCard {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Chaves de API dos Fornecedores")
                        .font(.system(size: 16, weight: .semibold))
                    Text("Cadastre as chaves de API oficiais para acesso direto aos provedores de IA. Todas as chaves são criptografadas e salvas no macOS Keychain com proteção por hardware.")
                        .font(.system(size: 12))
                        .foregroundStyle(DesktopStyle.muted)
                }
            }

            Text("Provedores de IA").font(.system(size: 15, weight: .medium))

            ForEach(AIProvider.allCases.filter { $0 != .apinex }) { provider in
                let providerKey = provider.rawValue
                let hasKey = savedKeyStatus[providerKey] ?? false
                let keyBinding = Binding<String>(
                    get: { apiKeys[providerKey] ?? "" },
                    set: { apiKeys[providerKey] = $0 }
                )
                let isTesting = testingProvider == providerKey
                let testResult = testResults[providerKey]

                settingsCard {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Image(systemName: provider.iconName)
                                .font(.system(size: 20))
                                .foregroundStyle(DesktopStyle.accent)
                                .frame(width: 28)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(provider.displayName)
                                    .font(.system(size: 14, weight: .semibold))
                                Text(provider == .nvidia ? "Catálogo oficial NVIDIA NIM" : "CLI oficial: \(provider.cliName)")
                                    .font(.system(size: 11))
                                    .foregroundStyle(DesktopStyle.muted)
                            }

                            Spacer()

                            if hasKey {
                                Label("Chave salva no Keychain", systemImage: "checkmark.circle.fill")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(.green)
                            } else {
                                Text("Nenhuma chave salva")
                                    .font(.system(size: 11))
                                    .foregroundStyle(DesktopStyle.muted)
                            }
                        }

                        HStack(spacing: 8) {
                            SecureField(hasKey ? "••••••••••••••••••••••••" : "Informe a chave de API de \(provider.displayName)", text: keyBinding)
                                .textFieldStyle(.plain)
                                .padding(9)
                                .background(DesktopStyle.surface, in: RoundedRectangle(cornerRadius: 8))
                                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(white: 0.22), lineWidth: 1))

                            Button("Salvar") {
                                let keyToSave = keyBinding.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !keyToSave.isEmpty else { return }
                                if provider == .nvidia && !keyToSave.hasPrefix("nvapi-") {
                                    testResults[providerKey] = (false, "Informe uma chave de API NVIDIA que comece com nvapi-.")
                                    return
                                }
                                do {
                                    try AccountKeychain.saveProviderKey(keyToSave, provider: provider)
                                    savedKeyStatus[providerKey] = true
                                    if provider == .nvidia { testKey(provider: provider) }
                                    else { testResults[providerKey] = (true, "Chave salva no Chaves do macOS.") }
                                } catch {
                                    testResults[providerKey] = (false, "Erro ao salvar: \(error.localizedDescription)")
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(testingProvider != nil || keyBinding.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                            Button {
                                testKey(provider: provider)
                            } label: {
                                if isTesting {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Text(provider == .nvidia ? "Carregar modelos" : "Testar")
                                }
                            }
                            .buttonStyle(.bordered)
                            .disabled(testingProvider != nil || (provider != .nvidia && keyBinding.wrappedValue.isEmpty && !hasKey))

                            if hasKey {
                                Button(role: .destructive) {
                                    try? AccountKeychain.deleteProviderKey(provider: provider)
                                    savedKeyStatus[providerKey] = false
                                    apiKeys[providerKey] = ""
                                    testResults[providerKey] = nil
                                    if provider == .nvidia { nvidiaCatalog = [] }
                                } label: {
                                    Image(systemName: "trash")
                                        .foregroundStyle(.red)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Remover chave")
                                .disabled(isTesting)
                            }
                        }

                        if let result = testResult {
                            HStack(spacing: 6) {
                                Image(systemName: result.success ? "checkmark.circle.fill" : "xmark.circle.fill")
                                    .foregroundStyle(result.success ? .green : .red)
                                Text(result.message)
                                    .font(.system(size: 11))
                                    .foregroundStyle(result.success ? .green : .red)
                            }
                            .padding(.top, 4)
                        }
                        if provider == .nvidia && !nvidiaCatalog.isEmpty {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 205), alignment: .leading)], spacing: 8) {
                                ForEach(nvidiaCatalog, id: \.self) { model in
                                    Text(model).font(.system(size: 11)).textSelection(.enabled)
                                }
                            }
                        }
                    }
                }
            }
        }
        .onAppear {
            loadProviderKeyStatuses()
        }
    }

    private func loadProviderKeyStatuses() {
        for provider in AIProvider.allCases {
            let key = AccountKeychain.readProviderKey(provider: provider)
            savedKeyStatus[provider.rawValue] = key != nil && !key!.isEmpty
        }
    }

    private func testKey(provider: AIProvider) {
        let providerKey = provider.rawValue
        testingProvider = providerKey
        let keyToTest = (apiKeys[providerKey]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? apiKeys[providerKey]!
            : (AccountKeychain.readProviderKey(provider: provider) ?? "")

        guard provider == .nvidia || !keyToTest.isEmpty else {
            testingProvider = nil
            testResults[providerKey] = (false, "Informe a chave de API para testar.")
            return
        }

        if provider == .nvidia && !keyToTest.isEmpty && !keyToTest.hasPrefix("nvapi-") {
            testingProvider = nil
            testResults[providerKey] = (false, "Informe uma chave de API NVIDIA que comece com nvapi-.")
            return
        }

        Task { @MainActor in
            defer { testingProvider = nil }
            do {
                let models = try await ProviderCatalogClient().models(provider: provider, key: keyToTest)
                if provider == .nvidia {
                    nvidiaCatalog = models
                    testResults[providerKey] = (true, "\(models.count) modelos no catálogo oficial da NVIDIA.")
                } else {
                    testResults[providerKey] = (true, "\(models.count) modelos retornados pelo provedor.")
                }
            } catch {
                if provider == .nvidia { nvidiaCatalog = [] }
                testResults[providerKey] = (false, error.localizedDescription)
            }
        }
    }

    private var wisdLiveSettingsPanel: some View {
        let snap = liveCoordinator.hardwareSnapshot
        return VStack(alignment: .leading, spacing: 20) {
            settingsCard {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Personalidade & Voz")
                        .font(.system(size: 15, weight: .semibold))
                    Picker("Personalidade", selection: Binding(
                        get: { liveCoordinator.selectedPersonalityID },
                        set: { liveCoordinator.switchPersonality(to: $0) }
                    )) {
                        ForEach(WisdLivePersonalityProfile.allBuiltIn) { profile in
                            Text("\(profile.name) — \(profile.subtitle)").tag(profile.id)
                        }
                    }
                    .pickerStyle(.radioGroup)

                    let voice = liveCoordinator.currentVoiceIdentity
                    Divider().padding(.vertical, 4)
                    settingsRow("Identidade vocal ativa", value: "\(voice.displayName) (F0 ~\(Int(voice.medianF0Hz.rounded())) Hz)")
                    Text(voice.timbreNotes)
                        .font(.system(size: 12))
                        .foregroundStyle(DesktopStyle.muted)
                }
            }

            settingsCard {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Motor Apple Silicon MLX & Idioma")
                        .font(.system(size: 15, weight: .semibold))

                    Picker("Motor MLX", selection: $liveCoordinator.selectedEngine) {
                        ForEach(WisdLiveEngineKind.allCases.filter { $0.isImplemented || $0 == liveCoordinator.selectedEngine }) { eng in
                            Text(eng.displayName).tag(eng)
                        }
                    }
                    .pickerStyle(.menu)

                    if let report = liveCoordinator.compatibilityReport(for: liveCoordinator.selectedEngine) {
                        switch report.state {
                        case .compatible:
                            Label("Compatível com este Mac · \(report.engine.quantizationLabel) · licença \(report.engine.licenseSummary)", systemImage: "checkmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(WisdTheme.success)
                        case .warning(let reason):
                            Label(reason, systemImage: "exclamationmark.triangle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(WisdTheme.warning)
                        case .incompatible(let reason, _):
                            Label(reason, systemImage: "xmark.octagon.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(WisdTheme.danger)
                        }
                    }

                    Divider().padding(.vertical, 4)

                    settingsRow("Idioma de fala", value: "Português (Brasil)")
                    if #available(macOS 26.0, *) {
                        Toggle("Automático local · Apple e LFM3", isOn: Binding(
                            get: { UserDefaults.standard.bool(forKey: WisdLiveCoordinator.automaticLocalModelKey) },
                            set: { UserDefaults.standard.set($0, forKey: WisdLiveCoordinator.automaticLocalModelKey) }
                        ))
                        Text("Usa o modelo local da Apple para perguntas gerais quando disponível. Pode demorar mais no primeiro pedido. O LFM3 atende os demais pedidos e mantém reconhecimento e voz.")
                            .font(.caption)
                    }
                }
            }

            settingsCard {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Privacidade Local-First")
                        .font(.system(size: 15, weight: .semibold))
                    Toggle("Salvar transcrições no chat ativo", isOn: $liveCoordinator.privacyPolicy.persistTranscripts)
                        .toggleStyle(.switch)
                    Toggle("Permitir fontes públicas da internet", isOn: Binding(
                        get: { UserDefaults.standard.bool(forKey: WisdLivePublicSources.enabledKey) },
                        set: { UserDefaults.standard.set($0, forKey: WisdLivePublicSources.enabledKey) }
                    ))
                    Link("Termos da fonte meteorológica MET Norway", destination: URL(string: "https://docs.api.met.no/doc/TermsOfService.html")!)
                    Toggle("Li e aceito os termos da fonte meteorológica", isOn: Binding(
                        get: { UserDefaults.standard.bool(forKey: WisdLivePublicSources.weatherTermsKey) },
                        set: { UserDefaults.standard.set($0, forKey: WisdLivePublicSources.weatherTermsKey) }
                    ))
                    Text("A pesquisa envia a consulta à Wikipédia. A previsão envia a cidade à Apple para obter coordenadas e as coordenadas ao MET Norway.")
                        .font(.caption)
                    TextField("Cidade da previsão (inclua estado ou país)", text: Binding(
                        get: { UserDefaults.standard.string(forKey: WisdLivePublicSources.weatherCityKey) ?? "" },
                        set: { UserDefaults.standard.set($0, forKey: WisdLivePublicSources.weatherCityKey) }
                    ))
                    TextField("Coordenadas da previsão (latitude longitude)", text: Binding(
                        get: { UserDefaults.standard.string(forKey: WisdLivePublicSources.coordinatesKey) ?? "" },
                        set: { UserDefaults.standard.set($0, forKey: WisdLivePublicSources.coordinatesKey) }
                    ))
                    Toggle("Permitir consultas explícitas ao Codex", isOn: $liveCoordinator.privacyPolicy.allowCloudEscalation)
                    Text("Ao dizer ‘consulte o Codex sobre’, só a pergunta é enviada à conta ChatGPT ativa, com o modelo do composer.")
                        .font(.caption)
                    settingsRow("Áudio", value: "Processado no Mac, sem gravação")
                }
            }

            settingsCard {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Telemetria do Hardware")
                            .font(.system(size: 15, weight: .semibold))
                        Spacer()
                        Button("Atualizar") {
                            liveCoordinator.refreshHardwareAndCompatibility()
                        }
                        .buttonStyle(.bordered)
                    }
                    settingsRow("Chip / GPU", value: "\(snap.chipName) · \(snap.gpuName)")
                    settingsRow("Núcleos CPU", value: "\(snap.cpuTotalCores) total (\(snap.cpuPerformanceCores)P / \(snap.cpuEfficiencyCores)E)")
                    settingsRow("Memória física / Metal", value: String(format: "%.0f GB RAM · teto Metal %.2f GB (%@)", snap.physicalRAMGB, snap.metalRecommendedWorkingSetGB, snap.tier.rawValue))
                    settingsRow("Memória disponível / Pressão", value: String(format: "%.0f MB livres · %@ · Térmico %@", snap.availableProcessMemoryMB, snap.memoryPressureLevel, snap.thermalLabel))
                    settingsRow("Disco livre", value: String(format: "%.2f GB", snap.freeDiskGB))
                    settingsRow("Motor", value: liveCoordinator.phase.rawValue)
                    settingsRow("Pico Metal do motor", value: String(format: "%.0f MB", liveCoordinator.peakMetalMB))
                    let liveAudio = liveCoordinator.audioEngine
                    settingsRow("Microfone", value: liveAudio.activeInputDeviceName)
                    settingsRow("Entrada física → PCM", value: "\(Int(liveAudio.inputDeviceSampleRate)) Hz → 16.000 Hz · \(liveAudio.captureFrames) amostras")
                    settingsRow("PCM → saída física", value: "24.000 Hz → \(Int(liveAudio.outputDeviceSampleRate)) Hz · \(liveAudio.playbackFrames) amostras renderizadas")
                    settingsRow("Processamento de voz do macOS", value: liveAudio.isVPIOActive ? "Ativo" : "Inativo")
                    settingsRow("Turnos enviados / reconhecidos", value: "\(liveCoordinator.sentVoiceTurns) / \(liveCoordinator.recognizedVoiceTurns)")
                    settingsRow("Blocos recebidos do motor", value: "\(liveCoordinator.receivedVoiceChunks)")
                    if let elapsed = liveCoordinator.lastEndOfSpeechToRenderMs {
                        settingsRow("Envio da fala → primeiro render", value: String(format: "%.0f ms", elapsed))
                    }
                    if let detail = liveCoordinator.statusBanner {
                        settingsRow("Último diagnóstico", value: detail)
                    }
                    Divider()
                    HStack {
                        Button(liveCoordinator.isSessionPresented ? "Encerrar diagnóstico" : "Testar sessão de voz") {
                            if liveCoordinator.isSessionPresented { liveCoordinator.dismissSession() }
                            else { liveCoordinator.presentSession() }
                        }
                        Button("Testar saída de áudio") { liveCoordinator.testPipelinePlayback() }
                            .disabled(liveCoordinator.phase != .listening || !liveAudio.playbackEnabled)
                        Button("Copiar relatório") { liveCoordinator.copyPipelineReport() }
                            .disabled(liveCoordinator.pipelineEvents.isEmpty)
                    }
                    .buttonStyle(.bordered)
                    Divider()
                    Picker("Caminho do microfone", selection: $liveCoordinator.microphoneTestMode) {
                        Text("Com processamento de voz").tag("VPIO")
                        Text("Sem processamento de voz").tag("Sem VPIO")
                        Text("Tap direto, sem conversão").tag("Direto")
                    }
                    .disabled(liveCoordinator.microphoneTestState != nil)
                    Button(liveCoordinator.microphoneTestState == nil ? "Iniciar teste de microfone" : "Encerrar teste de microfone") {
                        liveCoordinator.toggleMicrophoneTest()
                    }
                    .disabled(liveCoordinator.isSessionPresented)
                    if let state = liveCoordinator.microphoneTestState {
                        settingsRow("Estado da captura", value: state)
                        ProgressView("Nível de entrada", value: liveCoordinator.microphoneTestMeter)
                        settingsRow("Nível do microfone", value: liveCoordinator.microphoneTestReading)
                        settingsRow("Conversor", value: liveCoordinator.microphoneTestConverter)
                    }
                    ForEach(Array(liveCoordinator.pipelineEvents.suffix(10).enumerated()), id: \.offset) { _, event in
                        Text(event)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                    }
                }
            }
        }
    }

    private func loadArchive() {
        guard workspace.ready else { return }
        archiveNotice = nil
        let identity = workspace.accountIdentity
        workspace.request("thread/list", ["limit": 50, "archived": true, "currentAccountOnly": true]) { response in
            guard workspace.accountIdentity == identity else { return }
            if let result = response["result"] as? JSON {
                archived = (result["data"] as? [JSON] ?? []).compactMap(Conversation.init)
            } else {
                archiveNotice = (response["error"] as? JSON)?["message"] as? String ?? "Não foi possível ler os chats arquivados."
            }
        }
    }

    private var accountMenuIcon: some View {
        AccountActionIcon()
    }

    private func settingsRow(_ name: String, value: String) -> some View {
        HStack(alignment: .top) {
            Text(name)
            Spacer(minLength: 20)
            Text(value).foregroundStyle(DesktopStyle.muted).multilineTextAlignment(.trailing).textSelection(.enabled)
        }
    }

    private func settingsCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6, content: content).padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DesktopStyle.surface.opacity(0.6), in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(DesktopStyle.line))
    }

    private func themePreview(_ title: String, dark: Bool) -> some View {
        Button { appearance = dark ? "dark" : "light" } label: {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 0) {
                    RoundedRectangle(cornerRadius: 4).fill(dark ? Color.black : Color(white: 0.93)).frame(width: 32)
                    VStack(spacing: 8) {
                        Capsule().fill(dark ? Color(white: 0.2) : Color(white: 0.88)).frame(width: 72, height: 8)
                        Capsule().fill(dark ? Color(white: 0.2) : Color(white: 0.88)).frame(width: 100, height: 18)
                    }.frame(maxWidth: .infinity)
                }.frame(height: 110).background(dark ? Color(white: 0.055) : .white, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(DesktopStyle.line))
                Text(title)
            }.padding(12).frame(width: 195)
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(appearance == (dark ? "dark" : "light") ? DesktopStyle.accent : DesktopStyle.line))
        }
    }
}

// MARK: - Ícone de Ações de Conta (Exclamação em Círculo Azul +3px)

struct AccountActionIcon: View {
    // Renderizado diretamente via NSImage não-template para impedir que o AppKit/Menu
    // sobreponha ou apague a cor azul na renderização de botões/menus do macOS.
    private static let blueImage: NSImage = {
        let blue = NSColor(srgbRed: 0.12, green: 0.53, blue: 1.0, alpha: 1.0)
        let config = NSImage.SymbolConfiguration(pointSize: 19, weight: .semibold)
        guard let symbol = NSImage(systemSymbolName: "exclamationmark.circle", accessibilityDescription: "Ações da conta")?.withSymbolConfiguration(config) else {
            return NSImage()
        }
        let size = symbol.size
        let img = NSImage(size: size, flipped: false) { rect in
            blue.set()
            symbol.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1.0)
            rect.fill(using: .sourceIn)
            return true
        }
        img.isTemplate = false
        return img
    }()

    var body: some View {
        Image(nsImage: Self.blueImage)
            .renderingMode(.original)
            .frame(width: 32, height: 32)
            .contentShape(Rectangle())
    }
}
