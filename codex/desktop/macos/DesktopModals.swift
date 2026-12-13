import AppKit
import Foundation
import SwiftUI

// MARK: - Modal de Edição e Criação de Projetos (Fiel às Imagens 1 e 2)

struct ProjectModalView: View {
    @Environment(\.colorScheme) private var scheme
    let existingProject: ProjectItem?
    let onSave: (ProjectItem) -> Void
    let onDelete: (() -> Void)?
    let onCancel: () -> Void

    @State private var name: String = ""
    @State private var folders: [String] = []
    @State private var selectedIcon: String = "terminal"
    @State private var selectedIconColor: String = "red"
    @State private var showIconPicker: Bool = false
    @State private var iconSearchText: String = ""
    @State private var errorMessage: String?
    @State private var iconTab: String = "icons" // "emoji" ou "icons"

    private enum FocusField: Hashable {
        case name
        case iconSearch
    }

    @FocusState private var focusedField: FocusField?

    // 32 ícones exatos da Imagem 1 (4 linhas de 8 colunas)
    private let gridIcons: [String] = [
        // Linha 1
        "folder", "dollarsign.circle", "iphone", "graduationcap",
        "pencil", "paintbrush.pointed", "curlybraces", "terminal",
        // Linha 2
        "music.note", "popcorn", "atom", "paintpalette",
        "stethoscope", "seal", "leaf", "briefcase",
        // Linha 3
        "chart.bar", "scalemass", "dumbbell", "text.book.closed",
        "scale.3d", "globe.americas", "airplane", "network",
        // Linha 4
        "wrench.and.screwdriver", "pawprint", "flask", "brain.head.profile",
        "heart", "gift", "cube", "sparkles"
    ]

    private var filteredIcons: [String] {
        if iconSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return gridIcons
        }
        return gridIcons.filter { $0.localizedCaseInsensitiveContains(iconSearchText) }
    }

    init(
        existingProject: ProjectItem? = nil,
        onSave: @escaping (ProjectItem) -> Void,
        onDelete: (() -> Void)? = nil,
        onCancel: @escaping () -> Void
    ) {
        self.existingProject = existingProject
        self.onSave = onSave
        self.onDelete = onDelete
        self.onCancel = onCancel

        let initialName = existingProject?.name ?? ""
        let initialPaths = existingProject?.allPaths ?? []
        _name = State(initialValue: initialName)
        _folders = State(initialValue: initialPaths)
        _selectedIcon = State(initialValue: existingProject?.icon ?? "terminal")
        _selectedIconColor = State(initialValue: existingProject?.iconColor ?? "red")
    }

    var body: some View {
        let canSave = !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return WisdModalShell(
            title: existingProject == nil ? "Criar projeto" : "Editar projeto",
            subtitle: folders.isEmpty ? "Configure nome, ícone e pastas de origem" : "\(folders.count) pasta(s) vinculada(s)",
            statusColor: WisdTheme.iconAccent,
            width: 540,
            onClose: onCancel,
            footer: {
                HStack(spacing: 10) {
                    if existingProject != nil, let onDelete {
                        Button(action: onDelete) {
                            Text("Remover projeto local")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Color(red: 0.96, green: 0.45, blue: 0.45))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(WisdTheme.danger.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(WisdTheme.danger.opacity(0.28), lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }

                    Spacer()

                    WisdSecondaryButton("Cancelar", action: onCancel)
                        .keyboardShortcut(.cancelAction)

                    WisdPrimaryButton("Salvar", icon: "checkmark", disabled: !canSave) {
                        let projectID = existingProject?.id ?? UUID()
                        var mainPath = folders.first ?? ""
                        if mainPath.isEmpty {
                            let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/WisdAI/Projects/\(projectID.uuidString)")
                            do { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]); mainPath = root.path }
                            catch { errorMessage = "Não foi possível criar a pasta do projeto."; return }
                        }
                        let extras = folders.count > 1 ? Array(folders.dropFirst()) : []
                        let finalName = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            ? (mainPath.isEmpty ? "Novo Projeto" : URL(fileURLWithPath: mainPath).lastPathComponent)
                            : name.trimmingCharacters(in: .whitespacesAndNewlines)

                        let item = ProjectItem(
                            id: projectID,
                            name: finalName,
                            path: mainPath,
                            additionalPaths: extras,
                            icon: selectedIcon,
                            iconColor: selectedIconColor,
                            nameColor: existingProject?.nameColor ?? "primary",
                            pinned: existingProject?.pinned ?? false
                        )
                        onSave(item)
                    }
                }
            }
        ) {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    Button {
                        showIconPicker.toggle()
                    } label: {
                        Group {
                            if selectedIcon.hasPrefix("emoji:") {
                                Text(String(selectedIcon.dropFirst(6)))
                                    .font(.system(size: 20))
                            } else {
                                Image(systemName: selectedIcon)
                                    .font(.system(size: 18, weight: .medium))
                                    .foregroundStyle(DesktopColorHelper.color(named: selectedIconColor))
                            }
                        }
                        .frame(width: 32, height: 32)
                        .background(WisdTheme.elevated(scheme), in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(WisdTheme.border(scheme), lineWidth: 1))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .popover(isPresented: $showIconPicker, arrowEdge: .bottom) {
                        iconPickerPopover
                            .presentationBackground(.clear)
                    }

                    TextField("Nome do projeto", text: $name)
                        .textFieldStyle(.plain)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(WisdTheme.ink(scheme))
                        .focused($focusedField, equals: .name)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(WisdTheme.elevated(scheme)))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(focusedField == .name ? WisdTheme.accent.opacity(0.65) : WisdTheme.border(scheme), lineWidth: 1)
                )

                VStack(alignment: .leading, spacing: 8) {
                    Text("Pastas de origem")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(WisdTheme.muted(scheme))

                    VStack(spacing: 0) {
                        ForEach(Array(folders.enumerated()), id: \.offset) { index, folderPath in
                            HStack(spacing: 12) {
                                Image(systemName: "folder")
                                    .font(.system(size: 14))
                                    .foregroundStyle(WisdTheme.iconAccent)
                                Text(URL(fileURLWithPath: folderPath).lastPathComponent.isEmpty ? folderPath : URL(fileURLWithPath: folderPath).lastPathComponent)
                                    .font(.system(size: 13.5, weight: .medium))
                                    .foregroundStyle(WisdTheme.ink(scheme))
                                    .lineLimit(1)
                                Spacer()
                                Button {
                                    folders.remove(at: index)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 11))
                                        .foregroundStyle(WisdTheme.muted(scheme))
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 11)

                            Rectangle().fill(WisdTheme.divider(scheme)).frame(height: 1)
                        }

                        Button {
                            chooseFolder()
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "folder.badge.plus")
                                    .font(.system(size: 14))
                                    .foregroundStyle(WisdTheme.iconAccent)
                                Text("Adicionar pasta")
                                    .font(.system(size: 13.5, weight: .medium))
                                    .foregroundStyle(WisdTheme.ink(scheme))
                                Spacer()
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 11)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(WisdTheme.elevated(scheme)))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(WisdTheme.border(scheme), lineWidth: 1))
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(.system(size: 12))
                        .foregroundStyle(WisdTheme.danger)
                }
            }
        }
        .onAppear {
            if let existing = existingProject {
                name = existing.name
                folders = existing.allPaths
                selectedIcon = existing.icon
                selectedIconColor = existing.iconColor
            } else {
                name = ""
                folders = []
                selectedIcon = "terminal"
                selectedIconColor = "red"
            }
        }
    }

    // MARK: - Popover de Ícones (Estilo Unificado)
    private var iconPickerPopover: some View {
        WisdPopoverShell(
            title: "Ícone e Cor",
            subtitle: "Personalize a identificação do projeto",
            statusColor: DesktopColorHelper.color(named: selectedIconColor),
            width: 372,
            headerTrailing: {
                WisdHeaderPillButton(title: "Limpar") {
                    selectedIcon = "terminal"
                    selectedIconColor = "white"
                    iconSearchText = ""
                }
            }
        ) {
            VStack(spacing: 12) {
                HStack(spacing: 0) {
                    Button { iconTab = "emoji" } label: {
                        Text("Emoji")
                            .font(.system(size: 12.5, weight: iconTab == "emoji" ? .semibold : .medium))
                            .foregroundStyle(iconTab == "emoji" ? WisdTheme.ink(scheme) : WisdTheme.muted(scheme))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(iconTab == "emoji" ? WisdTheme.accent.opacity(0.28) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)

                    Button { iconTab = "icons" } label: {
                        Text("Ícones")
                            .font(.system(size: 12.5, weight: iconTab == "icons" ? .semibold : .medium))
                            .foregroundStyle(iconTab == "icons" ? WisdTheme.ink(scheme) : WisdTheme.muted(scheme))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(iconTab == "icons" ? WisdTheme.accent.opacity(0.28) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                }
                .padding(3)
                .background(WisdTheme.elevated(scheme), in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(WisdTheme.border(scheme), lineWidth: 1))

                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12))
                        .foregroundStyle(WisdTheme.muted(scheme))
                    TextField("Pesquisar ícones", text: $iconSearchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                        .foregroundStyle(WisdTheme.ink(scheme))
                        .focused($focusedField, equals: .iconSearch)

                    if !iconSearchText.isEmpty {
                        Button { iconSearchText = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(WisdTheme.muted(scheme))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .wisdFieldSurface(focused: focusedField == .iconSearch)

                HStack(spacing: 10) {
                    ForEach(DesktopColorHelper.availableColors, id: \.self) { colorName in
                        Button {
                            selectedIconColor = colorName
                        } label: {
                            Circle()
                                .fill(DesktopColorHelper.color(named: colorName))
                                .frame(width: 24, height: 24)
                                .overlay(
                                    Circle()
                                        .stroke(Color.white, lineWidth: selectedIconColor == colorName ? 2.5 : 0)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 2)

                if iconTab == "emoji" {
                    ScrollView {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 8), spacing: 8) {
                            ForEach(["📁", "💻", "🎨", "📚", "🚀", "💡", "🌍", "🎯", "🏠", "⚙️", "🧠", "🎵", "🎬", "💼", "🧪", "🌱",
                                     "⚡", "🔥", "✨", "⭐", "🏆", "📊", "🔒", "🔑", "🛠️", "📦", "🤖", "🌐", "💬", "📝", "🎉", "❤️"], id: \.self) { emoji in
                                Button {
                                    selectedIcon = "emoji:" + emoji
                                } label: {
                                    Text(emoji)
                                        .font(.system(size: 20))
                                        .frame(width: 32, height: 32)
                                        .background(selectedIcon == "emoji:" + emoji ? WisdTheme.accent.opacity(0.25) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .frame(maxHeight: 170)
                } else {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 8), spacing: 10) {
                        ForEach(filteredIcons, id: \.self) { iconName in
                            Button {
                                selectedIcon = iconName
                            } label: {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 8)
                                        .fill(selectedIcon == iconName ? WisdTheme.accent.opacity(0.25) : Color.clear)
                                        .frame(width: 32, height: 32)
                                    Image(systemName: iconName)
                                        .font(.system(size: 15))
                                        .foregroundStyle(DesktopColorHelper.color(named: selectedIconColor))
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(16)
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Selecionar Pasta"
        NSApp.activate(ignoringOtherApps: true)
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow else { return }
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            if !folders.contains(url.path) { folders.append(url.path) }
            if name.isEmpty { name = url.lastPathComponent }
        }
    }
}

// MARK: - Modal de Conexão Rápida e Otimizada de Contas de IA

struct AddAccountModalView: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var workspace: Workspace
    var existingAccount: AIAccount? = nil
    let onAdd: (AIAccount) -> Void
    let onCancel: () -> Void

    @State private var provider: AIProvider = .openai
    @State private var name = ""
    @State private var emailOrIdentity = ""
    @State private var password = ""
    @State private var accountID = UUID()
    @State private var connecting = false
    @State private var notice: String?
    @State private var isError = false
    @State private var catalog: [String] = []
    @State private var nvidiaProfileKeySaved = false
    @State private var catalogSelection: String?
    @State private var catalogSelectionTouched = false
    @State private var launchingClaudeLogin = false
    @State private var authSuccess = false
    @State private var showProviderPopover = false

    init(workspace: Workspace, existingAccount: AIAccount? = nil,
         onAdd: @escaping (AIAccount) -> Void, onCancel: @escaping () -> Void) {
        self.workspace = workspace
        self.existingAccount = existingAccount
        self.onAdd = onAdd
        self.onCancel = onCancel
        guard let account = existingAccount else { return }
        _provider = State(initialValue: account.provider)
        _name = State(initialValue: account.name)
        _emailOrIdentity = State(initialValue: account.emailOrIdentity)
        _accountID = State(initialValue: account.id)
        let isSavedCatalog = account.provider != .nvidia || account.catalogSource == "Catálogo NVIDIA NIM"
        _catalog = State(initialValue: isSavedCatalog ? account.models : [])
        let previousSelection = workspace.selectedAccount?.id == account.id && !workspace.automaticModelSelection
            && account.models.contains(workspace.selectedModel) ? workspace.selectedModel : nil
        _catalogSelection = State(initialValue: account.selectedCatalogModel ?? previousSelection)
        _authSuccess = State(initialValue: account.provider != .claude && account.provider != .nvidia && !account.models.isEmpty)
    }

    var body: some View {
        WisdModalShell(
            title: existingAccount == nil ? "Adicionar conta de IA" : "Editar conta de IA",
            subtitle: provider == .openai ? "Sessões oficiais do ChatGPT" : provider.displayName,
            statusColor: authSuccess ? WisdTheme.success : WisdTheme.iconAccent,
            width: 540,
            maxHeight: 470,
            onClose: onCancel,
            footer: {
                HStack {
                    WisdSecondaryButton(existingAccount == nil ? "Cancelar" : "Fechar", action: onCancel)
                        .keyboardShortcut(.cancelAction)

                    Spacer()

                    if provider == .openai && existingAccount == nil {
                        WisdPrimaryButton("Conectar pelo ChatGPT", icon: "person.crop.circle.badge.plus",
                                          disabled: !workspace.ready || workspace.busy || workspace.accountBusy) {
                            workspace.login(additionalAccount: true)
                            onCancel()
                        }
                    } else if provider != .openai {
                    WisdPrimaryButton(
                        existingAccount == nil ? "Salvar Conta" : "Salvar Alterações",
                        icon: "checkmark",
                        disabled: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || connecting || (provider == .apinex && catalog.isEmpty)
                    ) {
                        save()
                    }
                    }
                }
            }
        ) {
            VStack(alignment: .leading, spacing: 18) {
                // 1. Seletor de Provedor (Dropdown no padrão Popover unificado)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Fornecedor / Agente")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(WisdTheme.muted(scheme))

                    WisdDropdownTrigger(
                        icon: provider.iconName,
                        title: provider.displayName,
                        subtitle: [.nvidia, .apinex].contains(provider) ? "Catálogo por API" : "Agente CLI: \(provider.cliName)",
                        isPresented: showProviderPopover
                    ) {
                        showProviderPopover.toggle()
                    }
                    .disabled(existingAccount != nil || connecting)
                    .popover(isPresented: $showProviderPopover, arrowEdge: .bottom) {
                        WisdPopoverShell(
                            title: "Fornecedor / Agente",
                            subtitle: "Escolha o motor de IA para esta conta",
                            statusColor: WisdTheme.iconAccent,
                            width: 340
                        ) {
                            WisdPopoverSection {
                                VStack(spacing: 3) {
                                    ForEach(AIProvider.allCases) { p in
                                        WisdSelectableRow(
                                            icon: p.iconName,
                                            title: p.displayName,
                                            subtitle: [.nvidia, .apinex].contains(p) ? "Catálogo por API" : "Agente CLI: \(p.cliName)",
                                            selected: provider == p
                                        ) {
                                            provider = p
                                            if name.isEmpty || AIProvider.allCases.contains(where: { name.hasPrefix($0.displayName) }) {
                                                name = "\(p.displayName) - Conta"
                                            }
                                            catalog = []
                                            notice = nil
                                            authSuccess = false
                                            showProviderPopover = false
                                        }
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.top, 8)
                            }
                        }
                        .presentationBackground(.clear)
                    }
                }

                if provider == .openai {
                    if existingAccount == nil {
                        Text("Escolha a conta na página oficial do ChatGPT. Ela aparecerá no seletor depois que o login terminar e o Codex confirmar a sessão.")
                            .font(.system(size: 13))
                    }
                } else {
                if provider != .nvidia && provider != .apinex {
                HStack(spacing: 8) {
                    let cliPath = AgentCLIAuthenticator.locateCLI(for: provider)
                    if let path = cliPath {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(WisdTheme.success).font(.system(size: 13))
                        Text("CLI \(provider.cliName) detectado: \(path)")
                            .font(.system(size: 11)).foregroundStyle(WisdTheme.muted(scheme)).lineLimit(1)
                    } else {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(WisdTheme.warning).font(.system(size: 13))
                        Text("CLI \(provider.cliName) será baixado/incorporado para esta conta")
                            .font(.system(size: 11)).foregroundStyle(WisdTheme.muted(scheme))
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(WisdTheme.elevated(scheme), in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(WisdTheme.border(scheme), lineWidth: 1))

                }

                // 3. Credenciais da Conta
                VStack(alignment: .leading, spacing: 12) {
                    Text("Dados de Acesso da Conta")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(WisdTheme.ink(scheme))

                    VStack(alignment: .leading, spacing: 5) {
                        Text("Identificador do Perfil")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(WisdTheme.muted(scheme))
                        TextField("Ex: \(provider.displayName) Trabalho, \(provider.displayName) Pessoal", text: $name)
                            .wisdFieldSurface()
                    }

                    if provider == .claude {
                        Text("O Claude Code abre a página oficial da Anthropic. Digite seus dados nessa página. Se o navegador não abrir, use o link que a CLI mostra no Terminal.")
                            .font(.system(size: 12))
                            .foregroundStyle(WisdTheme.muted(scheme))

                        Button("Entrar no Claude pelo navegador", action: openClaudeLogin)
                            .disabled(launchingClaudeLogin || AgentCLIAuthenticator.locateCLI(for: .claude) == nil)
                    } else if provider == .apinex {
                        Text("O chat APINex envia as mensagens de texto deste chat ao provedor. Modelos pagos podem consumir créditos.")
                            .font(.system(size: 12))
                            .foregroundStyle(WisdTheme.muted(scheme))
                        SecureField("Chave de API APINex", text: $password)
                            .wisdFieldSurface()
                            .disabled(connecting)
                            .onChange(of: password) {
                                catalog = []
                                authSuccess = false
                                notice = nil
                            }
                    } else if provider == .nvidia {
                        Text("O chat envia texto à NVIDIA NIM. Salve a chave neste perfil ou use o arquivo local ~/.config/nvidia/agent.env.")
                            .font(.system(size: 12))
                            .foregroundStyle(WisdTheme.muted(scheme))
                        SecureField("Chave de API NVIDIA NIM", text: $password)
                            .wisdFieldSurface()
                            .disabled(connecting)
                            .onChange(of: password) {
                                authSuccess = false
                            }
                        if nvidiaProfileKeySaved {
                            Label("Chave deste perfil salva no Chaves do macOS", systemImage: "checkmark.circle")
                                .font(.system(size: 12))
                        }
                        if workspace.verifiedNVIDIAAccounts.contains(accountID) {
                            Label("Acesso à NVIDIA confirmado nesta sessão", systemImage: "checkmark.seal")
                                .font(.system(size: 12))
                        }
                        if existingAccount != nil {
                            Button("Salvar chave NVIDIA", action: saveNVIDIAProfileKey)
                                .disabled(connecting || password.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    } else {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Usuário ou E-mail da Conta")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(WisdTheme.muted(scheme))
                        TextField("Digite seu usuário ou e-mail de login do agente", text: $emailOrIdentity)
                            .wisdFieldSurface()
                    }

                    VStack(alignment: .leading, spacing: 5) {
                        Text("Senha da Conta")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(WisdTheme.muted(scheme))
                        SecureField("Digite a senha da sua conta de agente", text: $password)
                            .wisdFieldSurface()
                    }
                    }

                    Button {
                        if provider == .nvidia { loadNVIDIACatalog() }
                        else if provider == .apinex { loadAPInexCatalog() }
                        else { authenticateReal() }
                    } label: {
                        HStack(spacing: 8) {
                            if connecting {
                                ProgressView().controlSize(.small)
                                Text(provider == .nvidia ? "Em andamento…" : "Verificando sessão…")
                            } else {
                                Image(systemName: authSuccess ? "checkmark.seal.fill" : "lock.shield")
                                Text([.nvidia, .apinex].contains(provider) ? "Carregar modelos" : (provider == .claude ? "Verificar sessão oficial" : (authSuccess ? "Conta Autenticada de Verdade" : "Autenticar Conta no Agente CLI")))
                            }
                        }
                        .font(.system(size: 13, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(authSuccess ? WisdTheme.success.opacity(0.85) : WisdTheme.accent, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .foregroundStyle(Color.white)
                    }
                    .buttonStyle(.plain)
                    .disabled(connecting || (provider != .claude && provider != .nvidia && provider != .apinex && emailOrIdentity.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))

                    if let notice {
                        Text(notice)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(isError ? WisdTheme.danger : WisdTheme.success)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background((isError ? WisdTheme.danger : WisdTheme.success).opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                    }
                }

                }

                if !catalog.isEmpty {
                    catalogSection
                }
            }
        }
        .task {
            if let account = existingAccount {
                if account.provider == .nvidia {
                    nvidiaProfileKeySaved = AccountKeychain.hasProfileKey(accountID: account.id)
                    loadNVIDIACatalog()
                } else if account.provider != .openai, account.provider != .claude, account.provider != .apinex,
                          let pass = AccountKeychain.readAccountPassword(accountID: account.id) {
                    password = pass
                }
            } else if name.isEmpty {
                name = "\(provider.displayName) - Conta"
            }
        }
        .onChange(of: provider) {
            if existingAccount == nil {
                name = "\(provider.displayName) - Conta"
                catalog = []
                catalogSelection = nil
                catalogSelectionTouched = false
                password = ""
                notice = nil
                isError = false
                authSuccess = false
            }
        }
    }

    private var activeCatalogModel: String? {
        catalogSelection.flatMap { catalog.contains($0) ? $0 : nil }
    }

    private var catalogSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Modelos da conta · \(catalog.count)")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(WisdTheme.ink(scheme))
                Spacer()
                if provider == .nvidia {
                    Button("Testar modelo ativo", action: testNVIDIAGeneration)
                        .disabled(connecting || !password.isEmpty || activeCatalogModel == nil)
                }
            }

            LazyVStack(spacing: 3) {
                WisdSelectableRow(icon: "wand.and.stars", title: "Automático",
                                  selected: activeCatalogModel == nil) {
                    selectCatalogModel(nil)
                }
                ForEach(Array(catalog.enumerated()), id: \.offset) { _, model in
                    let title = AIProvider.modelDisplayName(for: model)
                    let isActive = activeCatalogModel == model
                    WisdSelectableRow(title: title, subtitle: title == model ? nil : model,
                                      selected: isActive, badge: isActive ? "Ativo" : nil,
                                      badgeColor: WisdTheme.success) {
                        selectCatalogModel(model)
                    }
                }
            }
            .disabled(workspace.busy || workspace.accountBusy)
        }
        .padding(12)
        .background(WisdTheme.elevated(scheme), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(WisdTheme.border(scheme), lineWidth: 1))
    }

    private func selectCatalogModel(_ model: String?) {
        catalogSelection = model
        catalogSelectionTouched = true
        if let account = existingAccount, provider != .apinex || password.isEmpty {
            workspace.chooseCatalogModel(model, accountID: account.id, refreshedCatalog: catalog)
        }
    }

    private func openClaudeLogin() {
        launchingClaudeLogin = true
        notice = nil
        isError = false
        Task { @MainActor in
            defer { launchingClaudeLogin = false }
            do {
                try await AgentCLIAuthenticator.openClaudeLogin()
                guard provider == .claude else { return }
                notice = "Conclua a entrada no navegador e volte para verificar a sessão."
            } catch {
                guard provider == .claude else { return }
                isError = true
                notice = error.localizedDescription
            }
        }
    }

    private func saveNVIDIAProfileKey() {
        let key = password
        let id = accountID
        connecting = true
        isError = false
        notice = "Salvando a chave no Chaves do macOS…"
        Task { @MainActor in
            defer { connecting = false }
            do {
                try await Task.detached {
                    try AccountKeychain.saveNVIDIAKey(key, accountID: id)
                }.value
                password = ""
                nvidiaProfileKeySaved = true
                workspace.setNVIDIAConnectionVerified(false, accountID: id)
                notice = "Chave NVIDIA salva no Chaves do macOS."
            } catch {
                isError = true
                notice = error.localizedDescription
            }
        }
    }

    private func testNVIDIAGeneration() {
        guard let model = activeCatalogModel else { return }
        let id = accountID
        let title = AIProvider.modelDisplayName(for: model)
        connecting = true
        isError = false
        authSuccess = false
        notice = "Lendo a credencial local da NVIDIA…"
        Task { @MainActor in
            defer { connecting = false }
            do {
                let key = try await Task.detached {
                    try AccountKeychain.nvidiaAPIKey(accountID: id)
                }.value
                notice = "Aguardando resposta de \(title)…"
                try await NVIDIAConnectionCheck.verify(model: model, key: key)
                notice = "A NVIDIA gerou uma resposta com \(title)."
                workspace.setNVIDIAConnectionVerified(true, accountID: id)
                authSuccess = true
            } catch {
                isError = true
                notice = error.localizedDescription
            }
        }
    }

    private func loadNVIDIACatalog() {
        guard !connecting else { return }
        connecting = true
        notice = nil
        isError = false
        Task { @MainActor in
            defer { connecting = false }
            do {
                catalog = try await ProviderCatalogClient().models(provider: .nvidia)
                notice = "\(catalog.count) modelos retornados pelo catálogo oficial da NVIDIA."
            } catch {
                isError = true
                notice = error.localizedDescription
            }
        }
    }

    private func loadAPInexCatalog() {
        let enteredKey = password
        let id = accountID
        connecting = true
        isError = false
        notice = nil
        Task { @MainActor in
            defer { connecting = false }
            do {
                let key = try await Task.detached {
                    let stored = enteredKey.isEmpty ? try AccountKeychain.read(accountID: id) : enteredKey
                    return try ProviderTextChatClient.validateKey(stored)
                }.value
                catalog = try await ProviderCatalogClient().models(provider: .apinex, key: key)
                notice = "\(catalog.count) modelos retornados pela APINex."
                authSuccess = true
            } catch {
                isError = true
                notice = error.localizedDescription
            }
        }
    }

    private func authenticateReal() {
        connecting = true
        notice = nil
        isError = false
        let targetProvider = provider
        let targetUser = emailOrIdentity
        let targetPass = password
        let targetID = accountID

        Task { @MainActor in
            defer { connecting = false }
            do {
                let result = try await AgentCLIAuthenticator.authenticate(
                    provider: targetProvider,
                    user: targetUser,
                    password: targetPass,
                    accountID: targetID
                )
                catalog = result.models
                authSuccess = true
                isError = false
                notice = result.sessionLabel
                if targetProvider == .claude { await workspace.refreshAllQuotasNow(force: true) }
            } catch {
                authSuccess = false
                isError = true
                notice = error.localizedDescription
            }
        }
    }

    private func save() {
        do {
            let enteredKey = password.trimmingCharacters(in: .whitespacesAndNewlines)
            if provider == .nvidia && !enteredKey.isEmpty {
                try AccountKeychain.saveNVIDIAKey(enteredKey, accountID: accountID)
                workspace.setNVIDIAConnectionVerified(false, accountID: accountID)
            } else if provider == .apinex && !enteredKey.isEmpty {
                try AccountKeychain.save(ProviderTextChatClient.validateKey(enteredKey), accountID: accountID)
            } else if provider != .claude && provider != .nvidia && provider != .apinex && !password.isEmpty {
                try AccountKeychain.saveAccountPassword(password, accountID: accountID)
            }
            var account = workspace.localDataRef?.aiAccounts.first { $0.id == accountID }
                ?? existingAccount ?? AIAccount(name: name, provider: provider, cliInstalled: false)
            account.id = accountID
            account.name = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "\(provider.displayName) - Conta"
                : name.trimmingCharacters(in: .whitespacesAndNewlines)
            account.emailOrIdentity = emailOrIdentity.trimmingCharacters(in: .whitespacesAndNewlines)
            account.apiKeyOrToken = nil
            account.cliPath = provider.usesHostedTextChat ? nil : AgentCLIAuthenticator.locateCLI(for: provider)
            account.cliInstalled = account.cliPath != nil
            let previousModel = account.currentModel
            if provider != .nvidia || !catalog.isEmpty {
                account.models = !catalog.isEmpty ? catalog : provider.defaultModels
                account.activeModelIndex = account.models.firstIndex(of: previousModel) ?? 0
                account.modelsUpdatedAt = Date()
                switch provider {
                case .nvidia: account.catalogSource = "Catálogo NVIDIA NIM"
                case .apinex: account.catalogSource = "Catálogo APINex"
                default: account.catalogSource = "Conta de Agente CLI (\(account.emailOrIdentity))"
                }
            }

            if catalogSelectionTouched { account.selectCatalogModel(activeCatalogModel) }
            onAdd(account)
            if let existingAccount, catalogSelectionTouched, workspace.selectedAccount?.id == existingAccount.id {
                workspace.applyCatalogSelection(account)
                workspace.selectedAccount = account
            }
        } catch {
            isError = true
            notice = error.localizedDescription
        }
    }
}

// MARK: - Modal de Alerta de Limite de Conta Atingido

struct AccountLimitAlertModalView: View {
    @Environment(\.colorScheme) private var scheme
    let exhaustedAccount: AIAccount
    let availableAccounts: [AIAccount]
    let onSelectAccount: (AIAccount) -> Void
    let onAddNewAccount: () -> Void
    let onCancel: () -> Void

    var body: some View {
        let validAccounts = availableAccounts.filter { $0.id != exhaustedAccount.id && $0.supportsExecution }

        return WisdModalShell(
            title: "Limite da sessão atingido",
            subtitle: "\(exhaustedAccount.name) · \(exhaustedAccount.provider.displayName)",
            statusColor: WisdTheme.warning,
            width: 500,
            onClose: onCancel,
            footer: {
                HStack {
                    WisdSecondaryButton("Pausar Tarefa", action: onCancel)
                    Spacer()
                    WisdPrimaryButton("Adicionar Outra Conta", icon: "plus", action: onAddNewAccount)
                }
            }
        ) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(WisdTheme.warning)
                        .frame(width: 40, height: 40)
                        .background(WisdTheme.warning.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
                    Text("O provedor informou um limite para esta sessão. Escolha outra conta conectada abaixo para retomar a tarefa imediatamente.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(WisdTheme.muted(scheme))
                }

                Rectangle().fill(WisdTheme.divider(scheme)).frame(height: 1)

                Text("Escolha outra conta conectada:")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(WisdTheme.muted(scheme))

                if validAccounts.isEmpty {
                    VStack(spacing: 10) {
                        Text("Nenhuma outra conta conectada possui saldo livre no momento.")
                            .font(.system(size: 12.5))
                            .foregroundStyle(WisdTheme.muted(scheme))
                        WisdPrimaryButton("Adicionar Nova Conta de IA", icon: "plus", action: onAddNewAccount)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(16)
                    .background(WisdTheme.elevated(scheme), in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(WisdTheme.border(scheme), lineWidth: 1))
                } else {
                    ScrollView {
                        VStack(spacing: 4) {
                            ForEach(validAccounts) { account in
                                WisdSelectableRow(
                                    icon: account.provider.iconName,
                                    title: account.name,
                                    subtitle: "Modelo ativo: \(AIProvider.modelDisplayName(for: account.currentModel))",
                                    trailing: {
                                        Image(systemName: "arrow.right.circle.fill")
                                            .font(.system(size: 15))
                                            .foregroundStyle(WisdTheme.iconAccent)
                                    }
                                ) {
                                    onSelectAccount(account)
                                }
                            }
                        }
                    }
                    .frame(maxHeight: 200)
                }
            }
        }
    }
}

// MARK: - View Auxiliar para Exibição de Tags de Modelos

struct WrapTagsView: View {
    let tags: [String]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(tags, id: \.self) { tag in
                Text(tag)
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color(white: 0.15), in: Capsule())
                    .overlay(Capsule().stroke(Color(white: 0.25), lineWidth: 1))
                    .foregroundStyle(Color.white)
            }
        }
    }
}
