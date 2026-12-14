import AppKit
import Combine
import SQLite3
import SwiftUI
import UniformTypeIdentifiers

typealias JSON = [String: Any]

struct Conversation: Identifiable, Codable, Equatable {
    var id: String
    var title: String
    var cwd: String
    var agyConversationId: String?
    var lastUpdated: Date?

    init(id: String, title: String, cwd: String, agyConversationId: String? = nil, lastUpdated: Date? = Date()) {
        self.id = id
        self.title = title
        self.cwd = cwd
        self.agyConversationId = agyConversationId
        self.lastUpdated = lastUpdated
    }

    init?(_ value: [String: Any]) {
        guard let id = value["id"] as? String, let cwd = value["cwd"] as? String else { return nil }
        self.id = id
        self.cwd = cwd
        let name = (value["title"] as? String) ?? (value["name"] as? String) ?? (value["preview"] as? String) ?? ""
        self.title = name.isEmpty ? "Nova conversa" : name
        self.agyConversationId = value["agyConversationId"] as? String
        self.lastUpdated = Date()
    }
}

struct PlanStep: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var title: String
    var status: String // "pending", "in_progress", "done", "skipped", "failed"
}

struct Message: Identifiable, Codable {
    var id: UUID = UUID()
    var author: String
    var text: String
    var kind: Kind = .text
    var detail: String?
    var status: String?
    var exitCode: Int?
    var turnId: String?
    var target: String?
    var output: String?
    var durationSeconds: Double?
    var subKind: String?
    var steps: [PlanStep]?

    enum Kind: String, Codable {
        case text, reasoning, command, fileChange, tool, web, plan

        var isAction: Bool {
            switch self {
            case .command, .fileChange, .tool, .web: return true
            case .text, .reasoning, .plan: return false
            }
        }
    }

    init(
        id: UUID = UUID(),
        author: String,
        text: String,
        kind: Kind = .text,
        detail: String? = nil,
        status: String? = nil,
        exitCode: Int? = nil,
        turnId: String? = nil,
        target: String? = nil,
        output: String? = nil,
        durationSeconds: Double? = nil,
        subKind: String? = nil,
        steps: [PlanStep]? = nil
    ) {
        self.id = id
        self.author = author
        self.text = text
        self.kind = kind
        self.detail = detail
        self.status = status
        self.exitCode = exitCode
        self.turnId = turnId
        self.target = target
        self.output = output
        self.durationSeconds = durationSeconds
        self.subKind = subKind
        self.steps = steps
    }
}

// MARK: - Banco de Dados Interno SQLite para Histórico de Chats e Mensagens

private let sqliteTransientDestructor = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

final class ChatStorage {
    static let shared = ChatStorage()
    private var db: OpaquePointer?
    private let lock = NSLock()
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private let legacyDirectory: URL

    init(inMemory: Bool = ProcessInfo.processInfo.processName.contains("Smoke")) {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        self.legacyDirectory = appSupport.appendingPathComponent("WisdAI/Chats", isDirectory: true)
        self.encoder.dateEncodingStrategy = .iso8601
        self.decoder.dateDecodingStrategy = .iso8601

        let dbPath: String
        if inMemory {
            dbPath = ":memory:"
        } else {
            let dbDir = appSupport.appendingPathComponent("WisdAI/Database", isDirectory: true)
            try? FileManager.default.createDirectory(at: dbDir, withIntermediateDirectories: true)
            dbPath = dbDir.appendingPathComponent("wisdai_history.sqlite").path
        }

        var handle: OpaquePointer?
        if sqlite3_open_v2(dbPath, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK {
            self.db = handle
            initializeSchema()
            if !inMemory {
                migrateLegacyJSONIfNeeded()
            }
        }
    }

    deinit {
        lock.lock()
        if let db {
            sqlite3_close_v2(db)
        }
        lock.unlock()
    }

    private func initializeSchema() {
        let schemaSQL = """
        PRAGMA journal_mode = WAL;
        PRAGMA synchronous = NORMAL;
        PRAGMA foreign_keys = ON;

        CREATE TABLE IF NOT EXISTS conversations (
            id TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            cwd TEXT NOT NULL,
            agy_conversation_id TEXT,
            last_updated REAL NOT NULL
        );

        CREATE TABLE IF NOT EXISTS messages (
            id TEXT PRIMARY KEY,
            thread_id TEXT NOT NULL,
            seq INTEGER NOT NULL,
            author TEXT NOT NULL,
            text TEXT NOT NULL,
            kind TEXT NOT NULL,
            detail TEXT,
            status TEXT,
            exit_code INTEGER,
            turn_id TEXT,
            target TEXT,
            output TEXT,
            duration_seconds REAL,
            sub_kind TEXT,
            steps_json TEXT
        );
        CREATE INDEX IF NOT EXISTS idx_messages_thread_seq ON messages(thread_id, seq);

        CREATE TABLE IF NOT EXISTS replaced_threads (
            id TEXT PRIMARY KEY
        );

        CREATE TABLE IF NOT EXISTS app_state (
            key TEXT PRIMARY KEY,
            value TEXT
        );
        """
        executeSQL(schemaSQL)
    }

    private func executeSQL(_ sql: String) {
        guard let db else { return }
        sqlite3_exec(db, sql, nil, nil, nil)
    }

    private func bindOptionalText(_ stmt: OpaquePointer?, index: Int32, value: String?) {
        if let value {
            sqlite3_bind_text(stmt, index, value, -1, sqliteTransientDestructor)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func readOptionalText(_ stmt: OpaquePointer?, col: Int32) -> String? {
        guard sqlite3_column_type(stmt, col) != SQLITE_NULL,
              let ptr = sqlite3_column_text(stmt, col) else { return nil }
        return String(cString: ptr)
    }

    private func migrateLegacyJSONIfNeeded() {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }

        var count: Int32 = 0
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM conversations;", -1, &stmt, nil) == SQLITE_OK {
            if sqlite3_step(stmt) == SQLITE_ROW {
                count = sqlite3_column_int(stmt, 0)
            }
            sqlite3_finalize(stmt)
        }
        guard count == 0 else { return }

        let indexURL = legacyDirectory.appendingPathComponent("conversations_index.json")
        guard let idxData = try? Data(contentsOf: indexURL),
              let convs = try? decoder.decode([Conversation].self, from: idxData),
              !convs.isEmpty else { return }

        lock.unlock()
        saveConversations(convs)
        for conv in convs {
            let file = legacyDirectory.appendingPathComponent("\(conv.id).json")
            if let data = try? Data(contentsOf: file),
               let msgs = try? decoder.decode([Message].self, from: data),
               !msgs.isEmpty {
                saveMessages(msgs, for: conv.id)
            }
        }
        lock.lock()
    }

    func loadConversations() -> [Conversation] {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return [] }

        let sql = """
        SELECT id, title, cwd, agy_conversation_id, last_updated FROM conversations
        WHERE id NOT IN (SELECT id FROM replaced_threads) ORDER BY last_updated DESC;
        """
        var stmt: OpaquePointer?
        var list: [Conversation] = []
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let id = readOptionalText(stmt, col: 0) else { continue }
                let title = readOptionalText(stmt, col: 1) ?? "Nova conversa"
                let cwd = readOptionalText(stmt, col: 2) ?? ""
                let agyId = readOptionalText(stmt, col: 3)
                let ts = sqlite3_column_double(stmt, 4)
                list.append(Conversation(
                    id: id,
                    title: title,
                    cwd: cwd,
                    agyConversationId: agyId,
                    lastUpdated: ts > 0 ? Date(timeIntervalSince1970: ts) : Date()
                ))
            }
            sqlite3_finalize(stmt)
        }
        return list
    }

    func upsertConversation(_ conv: Conversation) {
        saveConversations([conv])
    }

    func replacedThreadIDs() -> Set<String> {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return [] }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT id FROM replaced_threads;", -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        var ids = Set<String>()
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let id = readOptionalText(stmt, col: 0) { ids.insert(id) }
        }
        return ids
    }

    func saveConversations(_ conversations: [Conversation]) {
        guard !conversations.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }

        executeSQL("BEGIN IMMEDIATE;")
        let sql = """
        INSERT INTO conversations (id, title, cwd, agy_conversation_id, last_updated)
        VALUES (?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            title = CASE WHEN excluded.title != '' THEN excluded.title ELSE conversations.title END,
            cwd = CASE WHEN excluded.cwd != '' THEN excluded.cwd ELSE conversations.cwd END,
            agy_conversation_id = COALESCE(excluded.agy_conversation_id, conversations.agy_conversation_id),
            last_updated = MAX(conversations.last_updated, excluded.last_updated);
        """
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            for conv in conversations {
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                bindOptionalText(stmt, index: 1, value: conv.id)
                bindOptionalText(stmt, index: 2, value: conv.title)
                bindOptionalText(stmt, index: 3, value: conv.cwd)
                bindOptionalText(stmt, index: 4, value: conv.agyConversationId)
                sqlite3_bind_double(stmt, 5, (conv.lastUpdated ?? Date()).timeIntervalSince1970)
                sqlite3_step(stmt)
            }
            sqlite3_finalize(stmt)
        }
        executeSQL("COMMIT;")
    }

    func loadMessages(for threadID: String) -> [Message] {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return [] }

        let sql = """
        SELECT id, author, text, kind, detail, status, exit_code, turn_id, target, output, duration_seconds, sub_kind, steps_json
        FROM messages WHERE thread_id = ? ORDER BY seq ASC;
        """
        var stmt: OpaquePointer?
        var list: [Message] = []
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            bindOptionalText(stmt, index: 1, value: threadID)
            while sqlite3_step(stmt) == SQLITE_ROW {
                let idStr = readOptionalText(stmt, col: 0) ?? ""
                let msgID = UUID(uuidString: idStr) ?? UUID()
                let author = readOptionalText(stmt, col: 1) ?? "WisdAI"
                let text = readOptionalText(stmt, col: 2) ?? ""
                let kindRaw = readOptionalText(stmt, col: 3) ?? "text"
                let kind = Message.Kind(rawValue: kindRaw) ?? .text
                let detail = readOptionalText(stmt, col: 4)
                let status = readOptionalText(stmt, col: 5)
                let exitCode: Int? = sqlite3_column_type(stmt, 6) == SQLITE_NULL ? nil : Int(sqlite3_column_int(stmt, 6))
                let turnId = readOptionalText(stmt, col: 7)
                let target = readOptionalText(stmt, col: 8)
                let output = readOptionalText(stmt, col: 9)
                let duration: Double? = sqlite3_column_type(stmt, 10) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, 10)
                let subKind = readOptionalText(stmt, col: 11)
                var steps: [PlanStep]? = nil
                if let stepsStr = readOptionalText(stmt, col: 12),
                   let data = stepsStr.data(using: .utf8) {
                    steps = try? decoder.decode([PlanStep].self, from: data)
                }

                list.append(Message(
                    id: msgID,
                    author: author,
                    text: text,
                    kind: kind,
                    detail: detail,
                    status: status,
                    exitCode: exitCode,
                    turnId: turnId,
                    target: target,
                    output: output,
                    durationSeconds: duration,
                    subKind: subKind,
                    steps: steps
                ))
            }
            sqlite3_finalize(stmt)
        }
        return list
    }

    @discardableResult
    func saveMessages(_ messages: [Message], for threadID: String, replacing oldID: String? = nil) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let db, sqlite3_exec(db, "BEGIN IMMEDIATE;", nil, nil, nil) == SQLITE_OK else { return false }

        var delStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "DELETE FROM messages WHERE thread_id = ?;", -1, &delStmt, nil) == SQLITE_OK {
            bindOptionalText(delStmt, index: 1, value: threadID)
            sqlite3_step(delStmt)
            sqlite3_finalize(delStmt)
        }

        let insertSQL = """
        INSERT OR REPLACE INTO messages
        (id, thread_id, seq, author, text, kind, detail, status, exit_code, turn_id, target, output, duration_seconds, sub_kind, steps_json)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, insertSQL, -1, &stmt, nil) == SQLITE_OK {
            for (idx, m) in messages.enumerated() {
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                bindOptionalText(stmt, index: 1, value: m.id.uuidString)
                bindOptionalText(stmt, index: 2, value: threadID)
                sqlite3_bind_int(stmt, 3, Int32(idx))
                bindOptionalText(stmt, index: 4, value: m.author)
                bindOptionalText(stmt, index: 5, value: m.text)
                bindOptionalText(stmt, index: 6, value: m.kind.rawValue)
                bindOptionalText(stmt, index: 7, value: m.detail)
                bindOptionalText(stmt, index: 8, value: m.status)
                if let code = m.exitCode {
                    sqlite3_bind_int(stmt, 9, Int32(code))
                } else {
                    sqlite3_bind_null(stmt, 9)
                }
                bindOptionalText(stmt, index: 10, value: m.turnId)
                bindOptionalText(stmt, index: 11, value: m.target)
                bindOptionalText(stmt, index: 12, value: m.output)
                if let dur = m.durationSeconds {
                    sqlite3_bind_double(stmt, 13, dur)
                } else {
                    sqlite3_bind_null(stmt, 13)
                }
                bindOptionalText(stmt, index: 14, value: m.subKind)
                if let steps = m.steps,
                   let data = try? encoder.encode(steps),
                   let jsonStr = String(data: data, encoding: .utf8) {
                    bindOptionalText(stmt, index: 15, value: jsonStr)
                } else {
                    sqlite3_bind_null(stmt, 15)
                }
                let result = sqlite3_step(stmt)
                if oldID != nil && result != SQLITE_DONE {
                    sqlite3_finalize(stmt)
                    executeSQL("ROLLBACK;")
                    return false
                }
            }
            sqlite3_finalize(stmt)
        } else if oldID != nil {
            executeSQL("ROLLBACK;")
            return false
        }
        if let oldID, oldID != threadID {
            let copyConversation = """
            INSERT OR IGNORE INTO conversations (id, title, cwd, agy_conversation_id, last_updated)
            SELECT ?, title, cwd, agy_conversation_id, last_updated FROM conversations WHERE id = ?;
            """
            var copy: OpaquePointer?
            guard sqlite3_prepare_v2(db, copyConversation, -1, &copy, nil) == SQLITE_OK else {
                executeSQL("ROLLBACK;")
                return false
            }
            bindOptionalText(copy, index: 1, value: threadID)
            bindOptionalText(copy, index: 2, value: oldID)
            let copied = sqlite3_step(copy)
            sqlite3_finalize(copy)
            guard copied == SQLITE_DONE else {
                executeSQL("ROLLBACK;")
                return false
            }
            for sql in [
                "INSERT OR IGNORE INTO replaced_threads (id) VALUES (?);",
                "DELETE FROM messages WHERE thread_id = ?;",
                "DELETE FROM conversations WHERE id = ?;"
            ] {
                var stmt: OpaquePointer?
                guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                    executeSQL("ROLLBACK;")
                    return false
                }
                bindOptionalText(stmt, index: 1, value: oldID)
                let result = sqlite3_step(stmt)
                sqlite3_finalize(stmt)
                guard result == SQLITE_DONE else {
                    executeSQL("ROLLBACK;")
                    return false
                }
            }
        }
        if sqlite3_exec(db, "COMMIT;", nil, nil, nil) == SQLITE_OK { return true }
        executeSQL("ROLLBACK;")
        return false
    }

    func deleteThread(_ threadID: String) {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }

        executeSQL("BEGIN IMMEDIATE;")
        for sql in ["DELETE FROM messages WHERE thread_id = ?;", "DELETE FROM conversations WHERE id = ?;"] {
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                bindOptionalText(stmt, index: 1, value: threadID)
                sqlite3_step(stmt)
                sqlite3_finalize(stmt)
            }
        }
        executeSQL("COMMIT;")
    }

    func getLastSelectedThreadId() -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return nil }
        var stmt: OpaquePointer?
        var value: String?
        if sqlite3_prepare_v2(db, "SELECT value FROM app_state WHERE key = 'last_selected_thread_id';", -1, &stmt, nil) == SQLITE_OK {
            if sqlite3_step(stmt) == SQLITE_ROW {
                value = readOptionalText(stmt, col: 0)
            }
            sqlite3_finalize(stmt)
        }
        return value
    }

    func setLastSelectedThreadId(_ threadID: String?) {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }
        if let threadID {
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO app_state (key, value) VALUES ('last_selected_thread_id', ?);", -1, &stmt, nil) == SQLITE_OK {
                bindOptionalText(stmt, index: 1, value: threadID)
                sqlite3_step(stmt)
                sqlite3_finalize(stmt)
            }
        } else {
            executeSQL("DELETE FROM app_state WHERE key = 'last_selected_thread_id';")
        }
    }

    func checkpoint() {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }
        sqlite3_wal_checkpoint_v2(db, nil, SQLITE_CHECKPOINT_PASSIVE, nil, nil)
    }
}

struct Attachment: Identifiable {
    let id = UUID()
    let name: String
    let input: [String: Any]
    let conversationID: String?
    let projectPath: String?
}

struct AccountChoice: Identifiable {
    let id: String
    let label: String
    let active: Bool
    let workspaceID: String
}

struct ModelChoice: Identifiable {
    let id: String
    let name: String
    let efforts: [String]
    let defaultEffort: String
    let isDefault: Bool
}

struct Approval: Identifiable {
    let id = UUID()
    let requestID: Any
    let isFileChange: Bool
    let command: String?
    let reason: String?
    var backend: UUID? = nil
}

@MainActor
final class Workspace: ObservableObject {
    @Published var conversations: [Conversation] = []
    @Published var messages: [Message] = []
    @Published var project: URL? {
        didSet {
            if project?.path != oldValue?.path {
                refreshResolvedProjectContext(inspectGit: true)
            }
        }
    }
    @Published var resolvedProjectContext: ResolvedProjectContext = .empty
    let executionEventBus = ExecutionEventBus()
    private var activeTurnMetadataByThread: [String: UnifiedMessageMetadata] = [:]
    private struct ModelHandoff {
        let token = UUID()
        let backend: UUID
        let checkpoint: RecoveryCheckpoint
        let sourceTurnID: String
        let model: ModelChoice
    }
    @Published private var modelHandoff: ModelHandoff?
    private struct ProviderHandoff {
        let token = UUID()
        let source: ActiveThreadTask
        let destination: AIAccount
        let model: String
        let mode: Int
        let sourceProvider: AIProvider
        let cwd: String
        let originalInstruction: String
        let projectWriteScope: ProjectWriteScope?
        let automaticSandboxApproval: Bool

        var requiresPinnedProject: Bool { mode == 1 && (projectWriteScope != nil || sourceProvider != destination.provider) }
    }
    @Published private var providerHandoff: ProviderHandoff?
    private static let providerHandoffProjectChanged = "As pastas do projeto mudaram durante a troca. O histórico e as alterações foram preservados."
    private var handoffPending: Bool { modelHandoff != nil || providerHandoff != nil || hostedHandoffToken != nil }
    private struct TurnContinuation {
        let mode: Int
        let effort: String
        var originalInstruction: String? = nil
        var projectWriteScope: ProjectWriteScope? = nil
        var automaticSandboxApproval = false
    }
    private struct CLITurnContext {
        let id: String
        let cwd: String
        let instruction: String
        let mode: Int
        let projectWriteScope: ProjectWriteScope?
        let automaticSandboxApproval: Bool
    }
    private var activeCLITurnContext: CLITurnContext?
    @Published private var verifiedClaudeCLI: String?
    private var lastClaudeAuthProbe = Date.distantPast
    private var claudeAuthChecking = false
    private var claudeResultSucceeded = false
    private var claudeMessageID = ""
    private var antigravityFinishReason: String?
    private var cliContinuationTurnID: String?
    private var cliText: (key: String, turn: String, text: String)?
    private var cliTextFlush: Task<Void, Never>?
    private var explicitModelTurns = Set<String>()
    private var queuedFollowUpInstructionsByThread: [String: [(task: String, source: MessageInputSource, specialistProvider: AIProvider?, readOnly: Bool)]] = [:]
    @Published var selected: String?
    @Published var prompt = ""
    @Published var temporaryChat = false
    @Published var busy = false
    @Published var ready = false
    @Published var error: String?
    @Published var attachments: [Attachment] = []
    @Published var account = "Verificando conta…"
    @Published var plan: String?
    @Published var accountIdentity: String?
    @Published var usageWindows: [UsageWindow] = []
    @Published var creditBalance: String?
    @Published var resetCredits: Int?
    @Published var accountChoices: [AccountChoice] = []
    @Published var quota: [String] = []
    @Published var accountBusy = false
    @Published private(set) var scheduledBusy = false
    @Published var apiKeyInput = ""
    @Published var mode: Int = UserDefaults.standard.integer(forKey: "wisdcode.mode") {
        didSet {
            UserDefaults.standard.set(mode, forKey: "wisdcode.mode")
        }
    }
    @Published var automaticSandboxApproval = UserDefaults.standard.bool(forKey: "wisdcode.automaticSandboxApproval") {
        didSet { UserDefaults.standard.set(automaticSandboxApproval, forKey: "wisdcode.automaticSandboxApproval") }
    }
    @Published var models: [ModelChoice] = []
    @Published var apinexMaxTokens = UserDefaults.standard.object(forKey: "wisdcode.apinexMaxTokens") as? Int ?? 4096 {
        didSet { UserDefaults.standard.set(apinexMaxTokens, forKey: "wisdcode.apinexMaxTokens") }
    }

    @Published var automaticModelSelection = UserDefaults.standard.object(forKey: "wisdcode.automaticModelSelection") as? Bool ?? true {
        didSet { UserDefaults.standard.set(automaticModelSelection, forKey: "wisdcode.automaticModelSelection") }
    }

    func chooseModel(_ model: String?) {
        guard let account = selectedAccount ?? localDataRef?.activeAccount else {
            automaticModelSelection = model == nil
            if let model { selectedModel = model }
            return
        }
        chooseCatalogModel(model, accountID: account.id)
    }

    func chooseCatalogModel(_ model: String?, accountID: UUID, refreshedCatalog: [String]? = nil) {
        guard let local = localDataRef, var account = local.aiAccounts.first(where: { $0.id == accountID }) else { return }
        if let refreshedCatalog, let model, !account.models.contains(model), refreshedCatalog.contains(model) {
            local.syncModels(accountID: accountID, models: refreshedCatalog, source: account.catalogSource ?? account.provider.displayName)
            account = local.aiAccounts.first { $0.id == accountID } ?? account
        }
        guard account.selectCatalogModel(model) else { return }
        local.addAccount(account)
        if (selectedAccount ?? local.activeAccount)?.id == accountID {
            selectedAccount = account
            applyCatalogSelection(account)
        }
    }

    func applyCatalogSelection(_ account: AIAccount) {
        let explicit = account.selectedCatalogModel
        automaticModelSelection = explicit == nil
        selectedModel = explicit ?? account.currentModel
    }

    private func eligibleAccounts(_ accounts: [AIAccount], selected: AIAccount?) -> [AIAccount] {
        if let selected, selected.provider.usesHostedTextChat { return accounts.filter { $0.id == selected.id } }
        return accounts.filter { !$0.provider.usesHostedTextChat }
    }

    @Published var selectedModel: String = UserDefaults.standard.string(forKey: "wisdcode.model") ?? "auto" {
        didSet {
            UserDefaults.standard.set(selectedModel, forKey: "wisdcode.model")
        }
    }
    @Published var selectedEffort: String = UserDefaults.standard.string(forKey: "wisdcode.effort") ?? "default" {
        didSet {
            UserDefaults.standard.set(selectedEffort, forKey: "wisdcode.effort")
        }
    }
    @Published var activeTasks: [String: ActiveThreadTask] = [:]
    @Published var unseenCompletedThreads: Set<String> = []
    @Published var currentActivityNote: String?
    @Published var currentActivityDetail: String?
    @Published var currentActivityKind: TaskActivityStep.StepKind = .generic
    @Published var currentActivitySteps: [TaskActivityStep] = []
    @Published var currentActionMessageId: UUID?
    @Published var taskStartedAt: Date?

    var isTaskActiveForSelectedChat: Bool {
        if let selected, let task = activeTasks[selected], !task.status.isEmpty {
            return true
        }
        return busy
    }

    var reasoningLevel: ReasoningEffortLevel {
        get { ReasoningEffortLevel.from(value: selectedEffort) }
        set { selectedEffort = newValue.effortValue }
    }

    func recordActivity(
        threadId: String?,
        note: String,
        detail: String? = nil,
        kind: TaskActivityStep.StepKind = .generic,
        appendToTranscript: Bool = false
    ) {
        if let tid = threadId, activeTasks[tid] != nil {
            activeTasks[tid]?.addStep(note, detail: detail, kind: kind)
        }
        if threadId == nil || threadId == selected {
            currentActivityNote = note
            currentActivityDetail = detail
            currentActivityKind = kind
            if let last = currentActivitySteps.indices.last {
                currentActivitySteps[last].isCompleted = true
            }
            currentActivitySteps.append(TaskActivityStep(title: note, detail: detail, isCompleted: false, kind: kind))

            if appendToTranscript && kind != .response {
                if let prevId = currentActionMessageId, let idx = messages.firstIndex(where: { $0.id == prevId }) {
                    if messages[idx].status == "em andamento" {
                        messages[idx].status = "concluído"
                    }
                }
                let msgKind: Message.Kind = {
                    switch kind {
                    case .command: return .command
                    case .fileChange: return .fileChange
                    case .tool: return .tool
                    case .search: return .web
                    case .thinking: return .reasoning
                    case .generic: return .plan
                    case .response: return .text
                    }
                }()
                let stepMsg = Message(
                    id: UUID(),
                    author: "WisdAI",
                    text: note,
                    kind: msgKind,
                    detail: detail,
                    status: "em andamento",
                    turnId: turnID
                )
                currentActionMessageId = stepMsg.id
                messages.append(stepMsg)
                persistCurrentMessages()
            }
        }
    }

    func completeActivityStep(threadId: String?) {
        if let tid = threadId {
            activeTasks[tid]?.completeCurrentStep()
        }
        if threadId == nil || threadId == selected {
            if let last = currentActivitySteps.indices.last {
                currentActivitySteps[last].isCompleted = true
            }
            if let activeId = currentActionMessageId, let idx = messages.firstIndex(where: { $0.id == activeId }) {
                messages[idx].status = "concluído"
                currentActionMessageId = nil
                persistCurrentMessages()
            }
        }
    }

    func resetActivityState() {
        for idx in messages.indices where messages[idx].status == "em andamento" || messages[idx].status == "em execução" {
            messages[idx].status = "concluído"
        }
        currentActionMessageId = nil
        currentActivityNote = nil
        currentActivityDetail = nil
        currentActivityKind = .generic
        currentActivitySteps = []
        taskStartedAt = nil
        persistCurrentMessages()
    }
    @Published var limitAlertAccount: AIAccount?
    @Published var selectedAccount: AIAccount?
    @Published var modelsLoading = false
    @Published var quotaStore = UsageQuotaStore()
    @Published var recoveryNotices: [RecoveryCheckpoint] = []
    @Published var automaticFallback = UserDefaults.standard.object(forKey: "wisdcode.automaticFallback") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(automaticFallback, forKey: "wisdcode.automaticFallback")
            if automaticFallback { recovery.tick() }
        }
    }
    private let recoveryURL: URL
    private let transport: ((String, JSON, @escaping (JSON) -> Void) -> Void)?
    lazy var recovery = TurnRecoveryCoordinator(workspace: self, url: recoveryURL)
    private var quotaCancellable: AnyCancellable?
    private var quotaMonitorTask: Task<Void, Never>?
    private var lastAPIHeaderProbe: [UUID: Date] = [:]
    private var lastCLICatalogProbe: Date = .distantPast
    private var activeCLITurnModel: String = "auto"
    private var activeCLITurnAccountID: UUID?
    private var cliStepTokenCounts: [String: Int] = [:]
    private var cliDetectedLimit: (kind: ProviderLimit, until: Date, message: String)?
    private var cliExecutionError: String?
    private var persistDebounceTask: Task<Void, Never>?

    init(recoveryURL: URL? = nil, transport: ((String, JSON, @escaping (JSON) -> Void) -> Void)? = nil) {
        self.recoveryURL = recoveryURL ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/WisdAI/Recovery/\(Bundle.main.bundleIdentifier ?? "desktop")/checkpoints.json")
        self.transport = transport
        let savedConvs = ChatStorage.shared.loadConversations()
        self.conversations = savedConvs
        let lastId = ChatStorage.shared.getLastSelectedThreadId()
            ?? UserDefaults.standard.string(forKey: "wisdcode.desktop.lastSelectedThread")
        if let lastId,
           let conv = savedConvs.first(where: { $0.id == lastId }) ?? savedConvs.first {
            self.selected = conv.id
            self.project = conv.cwd.isEmpty ? nil : URL(fileURLWithPath: conv.cwd)
            self.messages = ChatStorage.shared.loadMessages(for: conv.id)
            UserDefaults.standard.set(conv.id, forKey: "wisdcode.desktop.lastSelectedThread")
        }
        self.refreshResolvedProjectContext(inspectGit: false)
        self.quotaCancellable = quotaStore.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        if transport == nil {
            startRealtimeQuotaMonitor()
        }
    }

    /// Safely purges obsolete legacy voice UserDefaults keys on rebuild startup without touching chats, accounts, or projects.
    static func cleanupObsoleteLegacyVoiceDefaults(defaults: UserDefaults = .standard) {
        let migration = "wisdai.migration.legacyVoiceDefaults.v1"
        guard !defaults.bool(forKey: migration) else { return }
        let obsoleteKeys = [
            "wisdai.voice.behaviorProfile.v1",
            "wisdai.voice.executionArchitecture",
            "wisdai.voice.hardwareTier",
            "wisdai.voice.identity.v1",
            "wisdai.voice.kokoroPreset",
            "wisdai.voice.mlxPort",
            "wisdai.voice.mlxTTSPort",
            "wisdai.voice.orbPalette",
            "wisdai.voice.policy.allowPaidVoiceAPIs",
            "wisdai.voice.policy.allowPersistentVoiceMemory",
            "wisdai.voice.policy.externalAudioConsentGranted",
            "wisdai.voice.policy.preferOnDeviceSpeechOnly",
            "wisdai.voice.policy.storeRawAudioRecordings",
            "wisdai.voice.preferredVoiceID",
            "wisdai.voice.presentationMode",
            "wisdai.voice.roleRouting.v1",
            "wisdai.voice.selectedLocalGGUF",
            "wisdai.voice.ttsEngineKind",
            "wisdai.voice.unifiedConfig.v5",
            "wisdcode.voice.cloudNeural",
            "wisdcode.voice.codexVoice",
            "wisdcode.voice.continuityEnabled",
            "wisdcode.voice.gender",
            "wisdcode.voice.greetingEnabled",
            "wisdcode.voice.identifier",
            "wisdcode.voice.orbPalette",
            "wisdcode.voice.soundsEnabled",
            "wisdcode.voice.speed",
        ]
        for key in obsoleteKeys {
            defaults.removeObject(forKey: key)
        }
        defaults.set(true, forKey: migration)
    }

    func shutdownGracefully() {
        activeHostedChatRequest?.task.cancel()
        activeHostedChatRequest = nil
        if let cliProc = activeCLIProcess, cliProc.isRunning {
            cliProc.terminate()
        }
        activeCLIProcess = nil
        for backend in backgroundBackends.values where backend.process.isRunning { backend.process.terminate() }
        backgroundBackends.removeAll()
        if let appProc = process, appProc.isRunning {
            appProc.terminate()
        }
        process = nil
        persistCurrentMessages()
        ChatStorage.shared.checkpoint()
    }
    @Published var modelsNotice: String?
    private var modelRequestID = UUID()
    weak var localDataRef: DesktopLocalData?
    @Published var pendingApprovals: [Approval] = []
    private var loginID: String?
    private var sentAttachments: [Attachment] = []
    private var process: Process?
    private var activeCLIProcess: Process?
    private struct HostedChatRun {
        let threadID: String
        let requestID: UUID
        let accountID: UUID
        let provider: AIProvider
        let chat: [ProviderTextChatClient.ChatMessage]
        let task: Task<Void, Never>
        let shouldPersist: Bool
        var text = ""
        var reportedModel: String?
        var nvidiaKey: String?
    }
    private var activeHostedChatRequest: HostedChatRun?
    @Published private var hostedHandoffToken: UUID?
    @Published private(set) var verifiedNVIDIAAccounts: Set<UUID> = []

    func setNVIDIAConnectionVerified(_ verified: Bool, accountID: UUID) {
        if verified && !verifiedNVIDIAAccounts.contains(accountID) {
            verifiedNVIDIAAccounts.insert(accountID)
        } else if !verified && verifiedNVIDIAAccounts.contains(accountID) {
            verifiedNVIDIAAccounts.remove(accountID)
        }
    }

    private var input: FileHandle?
    private var counter = 0
    private var pending: [Int: (JSON) -> Void] = [:]
    private var turnID: String?
    private var resumed: String?
    private var knownLastTurns: [String: String] = [:]
    private var loadedHistories = Set<String>()
    private var scheduledThreads: [String: (Bool, String?, String?) -> Void] = [:]
    private var streamedItems: [String: UUID] = [:]

    private struct BackgroundBackend {
        let process: Process
        let input: FileHandle
        let profile: String?
        var threads: Set<String>
    }
    private var backgroundBackends: [UUID: BackgroundBackend] = [:]
    private var backgroundItems: [String: Set<String>] = [:]

    private func isBackgroundThread(_ id: String) -> Bool {
        backgroundBackends.values.contains { $0.threads.contains(id) }
    }

    func canSelectAccount(_ account: AIAccount) -> Bool {
        guard !handoffPending, !accountBusy, !scheduledBusy, !recovery.isRecovering else { return false }
        if !busy && activeTasks.keys.allSatisfy({ isBackgroundThread($0) }) { return true }
        return account.provider == .openai && account.profileDirectory != backendProfile
            && canParkCurrentBackend
    }

    private var canParkCurrentBackend: Bool {
        guard !temporaryChat, activeCLIProcess == nil, !scheduledBusy, process != nil, input != nil,
              pendingApprovals.isEmpty, let selected,
              !isBackgroundThread(selected), let task = activeTasks[selected],
              task.turnId != nil else { return false }
        return activeTasks.values.filter { !isBackgroundThread($0.threadId) }.allSatisfy { $0.turnId != nil }
    }

    private func receiveBackground(_ line: Data, generation: UUID) {
        guard let backend = backgroundBackends[generation],
              let message = (try? JSONSerialization.jsonObject(with: line)) as? JSON,
              let method = message["method"] as? String,
              let params = message["params"] as? JSON else { return }
        if let id = message["id"] {
            if !handleApproval(method, params, id, backend: generation) {
                try? writeDirect(["id": id, "error": ["code": -32601, "message": "Interação indisponível neste cliente."]],
                                 to: backend.input)
            }
            return
        }
        guard let thread = params["threadId"] as? String, backend.threads.contains(thread),
              let task = activeTasks[thread], let expected = task.turnId else { return }
        let store = ChatStorage.shared
        if method == "item/completed", params["turnId"] as? String == expected,
           let item = params["item"] as? JSON, let id = item["id"] as? String,
           let entry = historyMessage(item, turnId: expected, skipExitedReview: false) {
            guard backgroundItems[thread, default: []].insert(id).inserted else { return }
            var saved = store.loadMessages(for: thread)
            if entry.author == "WisdAI", entry.kind == .text {
                Self.mergeCompletedAssistantMessage(entry, into: &saved)
            } else {
                saved.append(entry)
            }
            store.saveMessages(saved, for: thread)
            if selected == thread { messages = saved }
            return
        }
        guard method == "turn/completed", let turn = params["turn"] as? JSON,
              turn["id"] as? String == expected else { return }
        let status = turn["status"] as? String
        let kind: ExecutionEventKind = status == "completed" ? .taskCompleted : (status == "interrupted" ? .taskCancelled : .taskFailed)
        let failure = (turn["error"] as? JSON)?["message"] as? String
        let final = store.loadMessages(for: thread).last(where: { $0.turnId == expected && $0.author == "WisdAI" && $0.kind == .text })?.text
        publishExecutionEvent(threadId: thread, turnId: expected, kind: kind,
                              title: status == "completed" ? "Execução concluída" : "Execução encerrada",
                              detail: failure ?? final, succeeded: status == "completed")
        if let id = task.accountId {
            quotaStore.recordTokenUsage(accountID: id, modelID: task.modelName, tokens: 0, incrementRequest: true)
        }
        recovery.finished(thread)
        activeTasks.removeValue(forKey: thread)
        backgroundItems.removeValue(forKey: thread)
        if selected == thread { busy = false; resetActivityState() }
        else { unseenCompletedThreads.insert(thread) }
        backgroundBackends[generation]?.threads.remove(thread)
        if backgroundBackends[generation]?.threads.isEmpty == true {
            let retired = backgroundBackends.removeValue(forKey: generation)
            if generation != backendGeneration, let retired, retired.process.isRunning { retired.process.terminate() }
        }
    }

    private var backendProfile: String?
    private var backendGeneration = UUID()
    private var backendStarted = false
    private var loginReturnProfile: String?

    private func profileHome(_ profile: String, environment: [String: String]) throws -> URL {
        guard UUID(uuidString: profile) != nil else {
            throw RecoveryFailure.message("Identificador de perfil Codex inválido.")
        }
        let files = FileManager.default
        let support = try files.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                    appropriateFor: nil, create: true)
        let home = support.appendingPathComponent("WisdAI/CodexProfiles", isDirectory: true)
            .appendingPathComponent(profile, isDirectory: true)
        try files.createDirectory(at: home, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let base = environment["CODEX_HOME"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? files.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true)
        for name in ["config.toml", "rules", "AGENTS.md", "AGENTS.override.md"] {
            let item = base.appendingPathComponent(name)
            let link = home.appendingPathComponent(name)
            if files.fileExists(atPath: item.path), !files.fileExists(atPath: link.path),
               (try? files.destinationOfSymbolicLink(atPath: link.path)) == nil {
                try files.createSymbolicLink(at: link, withDestinationURL: item)
            }
        }
        return home
    }

    private func connectProfile(_ profile: String?, parkCurrent: Bool = false, completion: @escaping (Bool) -> Void) {
        if parkCurrent, let process, let input {
            persistCurrentMessages()
            let owned = Set(activeTasks.keys.filter { !isBackgroundThread($0) })
                .union(backgroundBackends[backendGeneration]?.threads ?? [])
            backgroundBackends[backendGeneration] = BackgroundBackend(process: process, input: input,
                                                                        profile: backendProfile, threads: owned)
            busy = false
            turnID = nil
            resetActivityState()
            newConversation()
        }
        let keepPrevious = backgroundBackends[backendGeneration] != nil
        backendGeneration = UUID()
        let previous = process
        process = nil
        input = nil
        pending.removeAll()
        if !keepPrevious, let previous, previous.isRunning { previous.terminate() }
        ready = false
        resumed = nil
        accountChoices = []
        accountIdentity = nil
        backendProfile = profile
        if let entry = backgroundBackends.first(where: { $0.value.profile == profile && $0.value.process.isRunning }) {
            backendGeneration = entry.key
            process = entry.value.process
            input = entry.value.input
            // Keep the existing turns on their original channel, including when that channel is selected again.
            ready = true
            completion(true)
        } else {
            connect(completion: completion)
        }
    }

    func connect(completion: ((Bool) -> Void)? = nil) {
        guard process == nil else { completion?(ready); return }
        if !backendStarted {
            backendStarted = true
            backendProfile = localDataRef?.activeAccount?.profileDirectory
        }
        let generation = backendGeneration
        guard let binary = Bundle.main.url(forAuxiliaryExecutable: "codex") ?? Bundle.main.url(forAuxiliaryExecutable: "WisdAI-engine") else {
            error = "Motor WisdAI ausente no aplicativo."
            ready = true
            loadModels()
            completion?(false)
            return
        }
        let child = Process()
        let outgoing = Pipe()
        let incoming = Pipe()
        child.executableURL = binary
        child.arguments = ["app-server"]
        var env = ProcessInfo.processInfo.environment
        if let backendProfile {
            do {
                env["CODEX_HOME"] = try profileHome(backendProfile, environment: env).path
            } catch {
                self.error = error.localizedDescription
                completion?(false)
                return
            }
            for key in ["OPENAI_API_KEY", "CODEX_AUTH_JSON", "OPENAI_ACCESS_TOKEN"] { env.removeValue(forKey: key) }
            child.arguments = ["-c", #"cli_auth_credentials_store="keyring""#, "app-server"]
        } else if (env["OPENAI_API_KEY"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let keychainOpenAIKey = AccountKeychain.readProviderKey(provider: .openai)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !keychainOpenAIKey.isEmpty {
            env["OPENAI_API_KEY"] = keychainOpenAIKey
        }
        child.environment = env
        guard Bundle.main.url(forAuxiliaryExecutable: "codex-code-mode-host") != nil else {
            error = "O componente codex-code-mode-host está ausente. Use a compilação completa do aplicativo para executar tarefas locais."
            ready = true
            loadModels()
            completion?(false)
            return
        }
        child.standardInput = outgoing
        child.standardOutput = incoming
        child.standardError = FileHandle.nullDevice
        child.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async {
                guard let self else { return }
                if let lost = self.backgroundBackends.removeValue(forKey: generation) {
                    self.pendingApprovals.removeAll { $0.backend == generation }
                    for thread in lost.threads {
                        self.publishExecutionEvent(threadId: thread, turnId: self.activeTasks[thread]?.turnId ?? "",
                                                   kind: .taskFailed, title: "Conexão do perfil de origem encerrada", succeeded: false)
                        self.activeTasks.removeValue(forKey: thread)
                        self.backgroundItems.removeValue(forKey: thread)
                        if self.selected == thread { self.busy = false }
                    }
                }
                guard self.backendGeneration == generation else { return }
                self.process = nil
                self.input = nil
                self.disconnected()
            }
        }
        do {
            try child.run()
            process = child
            input = outgoing.fileHandleForWriting
        } catch {
            self.error = error.localizedDescription
            completion?(false)
            return
        }

        let reader = incoming.fileHandleForReading
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var buffer = Data()
            while true {
                let chunk = reader.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let newline = buffer.firstIndex(of: 10) {
                    let line = Data(buffer[..<newline])
                    buffer.removeSubrange(...newline)
                    DispatchQueue.main.async {
                        guard let self else { return }
                        if let backend = self.backgroundBackends[generation] {
                            let event = (try? JSONSerialization.jsonObject(with: line)) as? JSON
                            let thread = (event?["params"] as? JSON)?["threadId"] as? String
                            if thread.map(backend.threads.contains) == true || self.backendGeneration != generation {
                                self.receiveBackground(line, generation: generation)
                            } else {
                                self.receive(line)
                            }
                        } else if self.backendGeneration == generation {
                            self.receive(line)
                        }
                    }
                }
            }
        }

        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.6.1"
        request("initialize", ["clientInfo": ["name": "wisdcode-desktop", "version": appVersion], "capabilities": ["experimentalApi": true]]) { [weak self] result in
            guard let self, self.accept(result) != nil else { completion?(false); return }
            self.write(["method": "initialized"])
            self.error = nil
            self.ready = true
            if let completion { completion(true); return }
            self.recovery.restore()
            self.refresh()
            self.refreshAccount()
            self.loadModels()
        }
    }

    func ensureConversationRegistered(id: String, title: String, cwd: String) {
        guard !temporaryChat else { return }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let previewTitle = trimmedTitle.isEmpty ? "Nova conversa" : String(trimmedTitle.prefix(48))
        let now = Date()

        if let idx = conversations.firstIndex(where: { $0.id == id }) {
            if conversations[idx].title.isEmpty || conversations[idx].title == "Nova conversa" {
                conversations[idx].title = previewTitle
            }
            if conversations[idx].cwd.isEmpty && !cwd.isEmpty {
                conversations[idx].cwd = cwd
            }
            conversations[idx].lastUpdated = now
            ChatStorage.shared.upsertConversation(conversations[idx])
        } else {
            let newConv = Conversation(id: id, title: previewTitle, cwd: cwd, lastUpdated: now)
            conversations.insert(newConv, at: 0)
            ChatStorage.shared.upsertConversation(newConv)
        }
        ChatStorage.shared.setLastSelectedThreadId(id)
        UserDefaults.standard.set(id, forKey: "wisdcode.desktop.lastSelectedThread")
    }

    func schedulePersistMessages() {
        persistDebounceTask?.cancel()
        persistDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            self?.persistCurrentMessages()
        }
    }

    func persistCurrentMessages() {
        persistDebounceTask?.cancel()
        guard let selected = self.selected, !temporaryChat else { return }
        ChatStorage.shared.saveMessages(self.messages, for: selected)
        if let idx = self.conversations.firstIndex(where: { $0.id == selected }) {
            self.conversations[idx].lastUpdated = Date()
            ChatStorage.shared.upsertConversation(self.conversations[idx])
        } else {
            let fallbackTitle = self.messages.first(where: { $0.author == "Você" })?.text ?? "Nova conversa"
            ensureConversationRegistered(id: selected, title: fallbackTitle, cwd: self.project?.path ?? "")
        }
        ChatStorage.shared.setLastSelectedThreadId(selected)
        UserDefaults.standard.set(selected, forKey: "wisdcode.desktop.lastSelectedThread")
    }

    func refresh() {
        request("thread/list", ["limit": 50, "currentAccountOnly": true]) { [weak self] response in
            guard let self, let result = self.accept(response) else { return }
            let replaced = ChatStorage.shared.replacedThreadIDs()
            let serverConvs = (result["data"] as? [JSON] ?? []).compactMap(Conversation.init).filter {
                !replaced.contains($0.id)
            }
            var merged = ChatStorage.shared.loadConversations()
            for sc in serverConvs {
                if let idx = merged.firstIndex(where: { $0.id == sc.id }) {
                    if merged[idx].title.isEmpty || merged[idx].title == "Nova conversa" {
                        merged[idx].title = sc.title
                    }
                    if merged[idx].cwd.isEmpty && !sc.cwd.isEmpty {
                        merged[idx].cwd = sc.cwd
                    }
                } else {
                    merged.append(sc)
                }
            }
            merged.sort { ($0.lastUpdated ?? .distantPast) > ($1.lastUpdated ?? .distantPast) }
            self.conversations = merged
            ChatStorage.shared.saveConversations(merged)
        }
    }

    func refreshAccount() {
        guard !recovery.transitioning else { return }
        request("account/read", [:]) { [weak self] response in
            guard let self, !self.recovery.transitioning else { return }
            guard let result = response["result"] as? JSON else {
                self.account = "Status da conta indisponível"
                return
            }
            if let info = result["account"] as? JSON {
                if info["type"] as? String == "apiKey" {
                    self.account = "Chave de API configurada"
                    self.plan = nil
                    self.accountIdentity = nil
                } else {
                    self.account = info["email"] as? String ?? (info["type"] as? String ?? "Conta conectada")
                    self.plan = info["planType"] as? String
                    self.accountIdentity = (result["userId"] as? String).map { user in
                        let route = (result["workspaceRouting"] as? JSON)?["chatgptAccountId"] as? String
                        return route.map { user + ":" + $0 } ?? user
                    }
                }
                if info["type"] as? String == "chatgpt" { self.refreshQuota() }
            } else {
                self.account = "Sem conta conectada"
                self.quota = []
                self.plan = nil
                self.accountIdentity = nil
                self.usageWindows = []
                self.creditBalance = nil
                self.resetCredits = nil
            }
        }
        request("accountSession/list", [:]) { [weak self] response in
            guard let self, !self.recovery.transitioning, let result = response["result"] as? JSON else { return }
            self.accountChoices = (result["sessions"] as? [JSON] ?? []).compactMap { session in
                guard let id = session["sessionId"] as? String,
                      let workspace = session["selectedWorkspaceAccountId"] as? String else { return nil }
                return AccountChoice(id: id, label: session["email"] as? String ?? "ChatGPT",
                                     active: session["isActive"] as? Bool ?? false, workspaceID: workspace)
            }
            self.localDataRef?.syncSessions(self.accountChoices, profile: self.backendProfile)
            if let preferredActive = self.localDataRef?.activeAccount {
                if self.selectedAccount?.id != preferredActive.id { self.applyCatalogSelection(preferredActive) }
                self.selectedAccount = preferredActive
            } else if let openAIActive = self.localDataRef?.aiAccounts.first(where: { $0.provider == .openai && $0.isActive && $0.sessionID != nil }) {
                self.selectedAccount = openAIActive
            }
            self.loadModels()
            self.refreshQuota()
        }
    }

    /// Inicia o loop contínuo em segundo plano para manter o uso/cota de cada conta e modelo atualizado em memória em tempo real.
    func startRealtimeQuotaMonitor() {
        quotaMonitorTask?.cancel()
        quotaMonitorTask = Task { @MainActor [weak self] in
            // Pequeno atraso inicial para aguardar DesktopLocalData conectar
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            while !Task.isCancelled {
                guard let self else { break }
                self.reconcileQuotaAndExpiredLimits()
                await self.refreshAllQuotasNow(force: false)
                try? await Task.sleep(nanoseconds: 8_000_000_000) // Atualiza a cada 8 segundos
            }
        }
    }

    /// Reconcilia em memória limites expirados, janelas renovadas e cooldowns ativos do journal de recuperação.
    func reconcileQuotaAndExpiredLimits() {
        guard let local = localDataRef else { return }
        let now = Date()

        // 1. Espelha cooldowns ativos do RecoveryJournal no UsageQuotaStore
        for cooldown in recovery.journal.cooldowns where cooldown.until > now {
            let parts = cooldown.key.split(separator: ":", maxSplits: 2).map(String.init)
            if parts.count >= 2 {
                let sessionId = parts[0]
                let workspaceId = parts[1]
                if let acc = local.aiAccounts.first(where: { $0.sessionID == sessionId && $0.workspaceID == workspaceId }) {
                    if parts.count == 3 {
                        quotaStore.markModelLimited(accountID: acc.id, modelID: parts[2], until: cooldown.until, reason: "Cooldown ativo de limite")
                    } else {
                        quotaStore.markAccountLimited(accountID: acc.id, models: acc.models, until: cooldown.until, reason: "Limite da conta em cooldown")
                    }
                }
            }
        }

        // 2. Desbloqueia contas/modelos cujo horário de renovação (resetsAt / cooldownUntil) já passou
        var accountsCopy = local.aiAccounts
        let unlocked = quotaStore.reconcileExpiredLimits(now: now, accounts: &accountsCopy)
        if unlocked > 0 || accountsCopy != local.aiAccounts {
            local.aiAccounts = accountsCopy
            if let current = selectedAccount, let refreshed = local.aiAccounts.first(where: { $0.id == current.id }) {
                selectedAccount = refreshed
            }
        }
    }

    /// Atualiza imediatamente em memória o estado de cota/limites de todas as contas conectadas usando apenas endpoints de leitura.
    func refreshAllQuotasNow(force: Bool) async {
        if force { quotaStore.isRefreshing = true }
        defer { if force { quotaStore.isRefreshing = false } }

        reconcileQuotaAndExpiredLimits()

        if ready && !accountBusy && !recovery.transitioning {
            refreshQuota()
        }

        guard let local = localDataRef else { return }
        let now = Date()
        if !claudeAuthChecking, let account = local.aiAccounts.first(where: { $0.provider == .claude }),
           force || now.timeIntervalSince(lastClaudeAuthProbe) >= 25 {
            lastClaudeAuthProbe = now
            claudeAuthChecking = true
            let cli = AgentCLIAuthenticator.locateCLI(for: .claude)
            if let cli, await AgentCLIAuthenticator.hasClaudeSubscriptionSession(at: cli) {
                verifiedClaudeCLI = cli
                if account.models != AIProvider.claude.defaultModels {
                    local.syncModels(accountID: account.id, models: AIProvider.claude.defaultModels, source: "Claude Code CLI")
                }
                if selectedAccount?.id == account.id {
                    selectedAccount = local.aiAccounts.first { $0.id == account.id }
                    loadModels()
                }
            } else {
                verifiedClaudeCLI = nil
            }
            claudeAuthChecking = false
        }

        // Sondagem de headers HTTP somente-leitura para contas com chave de API salva no Keychain
        let accountsSnapshot = local.aiAccounts
        for acc in accountsSnapshot {
            let interval = now.timeIntervalSince(lastAPIHeaderProbe[acc.id] ?? .distantPast)
            guard force || interval >= 25 else { continue }
            guard acc.provider != .gemini && acc.provider != .claude && acc.provider != .nvidia && acc.provider != .apinex else { continue }
            guard acc.provider != .openai || acc.sessionID == nil else { continue }

            let key = (try? AccountKeychain.read(accountID: acc.id, allowInteraction: false))
                ?? AccountKeychain.readProviderKey(provider: acc.provider, allowInteraction: false)
            guard let key, !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }

            lastAPIHeaderProbe[acc.id] = now
            let modelsList = acc.models.isEmpty ? acc.provider.defaultModels : acc.models
            if let probe = await ProviderCatalogClient().probeQuotaHeaders(provider: acc.provider, key: key) {
                quotaStore.updateFromHTTPHeaders(
                    accountID: acc.id,
                    models: probe.models ?? modelsList,
                    statusCode: probe.statusCode,
                    headers: probe.headers,
                    source: "HTTP Headers"
                )
            }
        }

        // Sincroniza catálogo vivo da Antigravity CLI (sem inferência) em intervalo seguro
        if !busy && activeCLIProcess == nil && (force || now.timeIntervalSince(lastCLICatalogProbe) >= 60) {
            let geminiAccounts = accountsSnapshot.filter { $0.provider == .gemini && $0.supportsExecution }
            if !geminiAccounts.isEmpty {
                lastCLICatalogProbe = now
                if let liveModels = try? await ProviderCatalogClient.antigravityModels(), !liveModels.isEmpty {
                    for gAcc in geminiAccounts {
                        if gAcc.models != liveModels {
                            local.syncModels(accountID: gAcc.id, models: liveModels, source: "Antigravity CLI")
                        }
                    }
                    if let current = selectedAccount, let refreshed = local.aiAccounts.first(where: { $0.id == current.id }) {
                        selectedAccount = refreshed
                    }
                }
            }
        }
    }

    private func refreshQuota() {
        request("account/rateLimits/read", [:]) { [weak self] response in
            guard let self, let result = response["result"] as? JSON else { return }
            self.resetCredits = (result["rateLimitResetCredits"] as? JSON)?["availableCount"] as? Int
            self.ingestRateLimitsPayload(result)
        }
    }

    private func ingestRateLimitsPayload(_ payload: JSON) {
        if let limits = payload["rateLimits"] as? JSON {
            updateQuota(limits)
        }
        let targetAccount: AIAccount? = {
            if let accIdStr = payload["accountId"] as? String,
               let found = localDataRef?.aiAccounts.first(where: { $0.workspaceID == accIdStr || $0.sessionID == accIdStr }) {
                return found
            }
            if let activeSession = accountChoices.first(where: \.active),
               let found = localDataRef?.aiAccounts.first(where: { $0.provider == .openai && $0.sessionID == activeSession.id && $0.workspaceID == activeSession.workspaceID }) {
                return found
            }
            if let pref = selectedAccount, pref.provider == .openai {
                return pref
            }
            return localDataRef?.aiAccounts.first(where: { $0.provider == .openai && $0.isActive })
                ?? localDataRef?.aiAccounts.first(where: { $0.provider == .openai })
        }()
        if let targetAccount {
            quotaStore.updateFromRateLimits(payload, account: targetAccount, fallbackModels: models.map(\.id))
        }
    }

    private func updateQuota(_ limits: JSON) {
        for key in ["primary", "secondary"] {
            if let data = limits[key] as? JSON, let used = data["usedPercent"] as? Int {
                let window = UsageWindow(id: key, used: used, minutes: data["windowDurationMins"] as? Int,
                                         reset: (data["resetsAt"] as? Double).map(Date.init(timeIntervalSince1970:)))
                usageWindows.removeAll { $0.id == key }
                usageWindows.append(window)
            }
        }
        if let credits = limits["credits"] as? JSON {
            creditBalance = credits["unlimited"] as? Bool == true ? "Ilimitado" : credits["balance"] as? String
        }

        let updates = ["primary", "secondary"].compactMap { key -> String? in
            guard let window = limits[key] as? JSON, let used = window["usedPercent"] as? Int else { return nil }
            let interval = (window["windowDurationMins"] as? Int).map { " em \($0) min" } ?? ""
            let reset = (window["resetsAt"] as? Double).map {
                " · renova " + Date(timeIntervalSince1970: $0).formatted(date: .abbreviated, time: .shortened)
            } ?? ""
            return "\(used)% usado\(interval)\(reset)"
        }
        if !updates.isEmpty { quota = updates }
    }

    private var sessionsBeforeAdditionalLogin: Set<String>?

    func login() { login(additionalAccount: false) }

    func login(additionalAccount: Bool) {
        guard activeTasks.isEmpty, !scheduledBusy, ready, !busy, !accountBusy, !recovery.isRecovering else { return }
        if additionalAccount {
            accountBusy = true
            let previous = backendProfile
            loginReturnProfile = previous
            sessionsBeforeAdditionalLogin = Set(localDataRef?.aiAccounts.compactMap(\.sessionID) ?? [])
            connectProfile(UUID().uuidString) { [weak self] ready in
                guard let self else { return }
                if ready { self.beginChatGPTLogin() }
                else { self.restoreProfileAfterLoginFailure("Não foi possível iniciar o perfil separado.") }
            }
        } else {
            accountBusy = true
            beginChatGPTLogin()
        }
    }

    private func restoreProfileAfterLoginFailure(_ message: String?) {
        let previous = loginReturnProfile
        let wasAdding = sessionsBeforeAdditionalLogin != nil
        loginReturnProfile = nil
        sessionsBeforeAdditionalLogin = nil
        loginID = nil
        if wasAdding {
            connectProfile(previous) { [weak self] _ in
                guard let self else { return }
                self.accountBusy = false
                self.refreshAccount()
                self.error = message
            }
        } else {
            accountBusy = false
            if let message { error = message }
        }
    }

    private func beginChatGPTLogin() {
        request("account/login/start", ["type": "chatgpt"]) { [weak self] response in
            guard let self else { return }
            guard let result = self.accept(response),
                  let address = result["authUrl"] as? String, let url = URL(string: address),
                  url.scheme == "https",
                  let loginID = result["loginId"] as? String else {
                self.restoreProfileAfterLoginFailure(self.error ?? "Não foi possível iniciar o login oficial.")
                return
            }
            self.loginID = loginID
            DispatchQueue.main.async {
                if !NSWorkspace.shared.open(url) {
                    self.cancelLogin()
                    self.error = "Não foi possível abrir o navegador."
                }
            }
        }
    }

    func loginWithApiKey() {
        let key = apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard activeTasks.isEmpty, !scheduledBusy, ready, !busy, !accountBusy, !key.isEmpty else { return }
        accountBusy = true
        request("account/login/start", ["type": "apiKey", "apiKey": key]) { [weak self] response in
            guard let self else { return }
            self.accountBusy = false
            if self.accept(response) != nil {
                self.apiKeyInput = ""
                self.accountChanged()
            }
        }
    }

    func cancelLogin() {
        guard let loginID else { return }
        request("account/login/cancel", ["loginId": loginID]) { [weak self] response in
            guard let self else { return }
            if self.accept(response) != nil {
                self.restoreProfileAfterLoginFailure(nil)
            }
        }
    }

    func switchAccount(_ choice: AccountChoice) {
        guard activeTasks.isEmpty, !scheduledBusy, !busy, !accountBusy, !recovery.isRecovering else { return }
        accountBusy = true; recovery.transitioning = true
        Task { @MainActor in
            defer { recovery.transitioning = false; accountBusy = false; refreshAccount() }
            do {
                _ = try await recoveryRPC("accountSession/switch", ["sessionId": choice.id, "accountId": choice.workspaceID, "allowBrowserLogin": false])
                let verified = try await recoveryRPC("accountSession/list", [:])
                guard let active = (verified["sessions"] as? [JSON])?.first(where: { $0["isActive"] as? Bool == true }),
                      active["sessionId"] as? String == choice.id, active["selectedWorkspaceAccountId"] as? String == choice.workspaceID else {
                    throw RecoveryFailure.message("Faça login nesta sessão antes de continuar. A troca ainda não foi confirmada.")
                }
                let catalog = try await recoveryRPC("model/list", [:])
                applyRecoverySession(verified, models: Self.parseModels(catalog))
                refresh()
            } catch { self.error = error.localizedDescription }
        }
    }

    func logout() {
        guard activeTasks.isEmpty, ready, !busy, !accountBusy, !scheduledBusy, !recovery.isRecovering else { return }
        recovery.pauseAll()
        accountBusy = true
        request("account/logout", [:]) { [weak self] response in
            guard let self else { return }
            self.accountBusy = false
            if self.accept(response) != nil {
                self.messages = []
                self.conversations = []
                self.selected = nil
                self.resumed = nil
                self.refreshAccount()
            }
        }
    }

    private func accountChanged() {
        guard !recovery.transitioning else { return }
        quota = []
        usageWindows = []
        creditBalance = nil
        resetCredits = nil
        accountIdentity = nil
        plan = nil
        resumed = nil
        models = []
        selectedAccount = nil
        selectedModel = "auto"
        refreshAccount()
        refresh()
    }

    func loadModels() {
        guard !recovery.transitioning else { return }
        let currentAcc = selectedAccount ?? localDataRef?.activeAccount
        if let acc = currentAcc, acc.provider != .openai, !acc.models.isEmpty {
            self.models = acc.models.enumerated().map { index, modelId in
                ModelChoice(id: modelId, name: AIProvider.modelDisplayName(for: modelId), efforts: ["default"], defaultEffort: "default", isDefault: index == 0)
            }
            if !acc.models.contains(selectedModel) {
                selectedModel = acc.currentModel
            }
            modelsLoading = false
            modelsNotice = nil
            return
        }
        let requestID = UUID()
        modelRequestID = requestID
        let session = accountChoices.first(where: \.active)?.id
        let routing = accountChoices.first(where: \.active)?.workspaceID
        modelsLoading = true
        modelsNotice = nil
        request("model/list", [:]) { [weak self] response in
            guard let self, !self.recovery.transitioning, self.modelRequestID == requestID else { return }
            if let session {
                guard self.accountChoices.first(where: \.active)?.id == session,
                      self.accountChoices.first(where: \.active)?.workspaceID == routing else { return }
            }
            self.modelsLoading = false
            guard let result = response["result"] as? JSON else {
                self.models = []
                self.modelsNotice = (response["error"] as? JSON)?["message"] as? String ?? "Catálogo indisponível."
                return
            }
            let choices = Self.parseModels(result)
            let realIds = choices.map(\.id)
            let activeSessionId = session ?? self.accountChoices.first(where: \.active)?.id
            if let account = (self.selectedAccount?.provider == .openai ? self.selectedAccount : nil)
                ?? self.localDataRef?.aiAccounts.first(where: { $0.provider == .openai && ($0.sessionID == activeSessionId || $0.isActive) }) {
                self.localDataRef?.syncModels(accountID: account.id, models: realIds, source: "Codex model/list")
                if self.selectedAccount?.id == account.id || self.selectedAccount?.provider == .openai {
                    self.selectedAccount = self.localDataRef?.aiAccounts.first { $0.id == account.id }
                }
            }

            // Only replace active workspace model choices if OpenAI is currently active (avoid clobbering Gemini/Claude list mid-switch).
            let currentProvider = (self.selectedAccount ?? self.localDataRef?.activeAccount)?.provider ?? .openai
            guard currentProvider == .openai else { return }

            self.models = choices
            if choices.isEmpty { self.modelsNotice = "O motor não informou modelos para esta sessão." }

            if self.selectedModel == "auto" || !choices.contains(where: { $0.id == self.selectedModel }) {
                self.selectedModel = choices.first(where: \.isDefault)?.id ?? choices.first?.id ?? "auto"
            }
            if self.selectedEffort != "default",
               let active = choices.first(where: { $0.id == self.selectedModel }),
               !active.efforts.contains(self.selectedEffort) {
                self.selectedEffort = "default"
            }
        }
    }

    static func parseModels(_ result: JSON) -> [ModelChoice] {
        return (result["data"] as? [JSON] ?? []).compactMap { raw -> ModelChoice? in
                guard raw["hidden"] as? Bool != true,
                      let slug = (raw["model"] as? String) ?? (raw["id"] as? String) else { return nil }
                let efforts = (raw["supportedReasoningEfforts"] as? [Any] ?? []).compactMap { value -> String? in
                    if let text = value as? String { return text }
                    if let object = value as? JSON { return (object["effort"] as? String) ?? (object["id"] as? String) }
                    return nil
            }
                return ModelChoice(id: slug, name: raw["displayName"] as? String ?? slug,
                                   efforts: efforts, defaultEffort: raw["defaultReasoningEffort"] as? String ?? "medium",
                                   isDefault: raw["isDefault"] as? Bool ?? false)
        }
    }

    var currentEfforts: [String] {
        if selectedModel != "auto",
           let model = models.first(where: { $0.id == selectedModel }), !model.efforts.isEmpty {
            return model.efforts
        }
        return ["minimal", "low", "medium", "high", "xhigh"]
    }

    @discardableResult
    func setMode(_ value: Int) -> Bool {
        guard !busy, (0...2).contains(value) else { return false }
        mode = value
        resumed = nil
        return true
    }

    func modeName() -> String {
        switch mode {
        case 1: return automaticSandboxApproval ? "Aprovar no sandbox" : "Solicitar aprovação"
        case 2: return "Acesso completo"
        default: return "Somente leitura"
        }
    }

    func modelName() -> String {
        if selectedModel == "auto" { return models.first(where: \.isDefault)?.name ?? "Modelo automático" }
        return models.first(where: { $0.id == selectedModel })?.name ?? selectedModel
    }

    func effortName() -> String {
        selectedEffort == "default" ? "Padrão" : effortLabel(selectedEffort)
    }

    func effortLabel(_ value: String) -> String {
        ReasoningEffortLevel.from(value: value).title
    }

    private func handleApproval(_ method: String, _ parameters: JSON, _ requestID: Any, backend: UUID? = nil) -> Bool {
        guard method == "item/commandExecution/requestApproval" || method == "item/fileChange/requestApproval" else { return false }
        let approval = Approval(requestID: requestID,
                                isFileChange: method == "item/fileChange/requestApproval",
                                command: parameters["command"] as? String,
                                reason: parameters["reason"] as? String, backend: backend)
        pendingApprovals.append(approval)
        publishExecutionEvent(
            threadId: parameters["threadId"] as? String ?? selected ?? "approval",
            turnId: parameters["turnId"] as? String ?? turnID ?? "",
            kind: .approvalRequired,
            title: approval.isFileChange ? "Aprovação de edição necessária" : "Aprovação de comando necessária",
            detail: approval.command ?? approval.reason ?? "Confirme na tela para prosseguir"
        )
        return true
    }

    func respondApproval(_ approval: Approval, decision: String) {
        pendingApprovals.removeAll { $0.id == approval.id }
        let response: JSON = ["id": approval.requestID, "result": ["decision": decision]]
        if let backend = approval.backend {
            guard let input = backgroundBackends[backend]?.input else { return }
            try? writeDirect(response, to: input)
        } else {
            write(response)
        }
    }

    private func statusLabel(_ raw: String?) -> String? {
        switch raw {
        case "inProgress": return "em andamento"
        case "completed": return "concluído"
        case "failed": return "falhou"
        case "declined": return "recusado"
        default: return raw
        }
    }

    private func patchKindLabel(_ raw: String) -> String {
        switch raw {
        case "add": return "novo"
        case "delete": return "removido"
        case "update": return "alterado"
        default: return raw
        }
    }

    private func fileChangeText(_ changes: [JSON]) -> String {
        changes.compactMap { change -> String? in
            guard let path = change["path"] as? String else { return nil }
            var kindName = "alterado"
            if let kind = change["kind"] as? JSON, let type = kind["type"] as? String { kindName = patchKindLabel(type) }
            else if let kind = change["kind"] as? String { kindName = patchKindLabel(kind) }
            let diff = change["diff"] as? String ?? ""
            return diff.isEmpty ? "\(path) (\(kindName))" : "\(path) (\(kindName))\n\(diff)"
        }.joined(separator: "\n\n")
    }

    private func fileChangeSummary(_ changes: [JSON]) -> (target: String, subKind: String) {
        let names = changes.compactMap { ($0["path"] as? String).map { URL(fileURLWithPath: $0).lastPathComponent } }
        let target: String
        if names.isEmpty { target = "arquivos do projeto" }
        else if names.count == 1 { target = names[0] }
        else { target = "\(names[0]) +\(names.count - 1)" }

        let firstKind = (changes.first?["kind"] as? JSON)?["type"] as? String ?? (changes.first?["kind"] as? String ?? "update")
        let subKind = firstKind == "add" ? "write" : "edit"
        return (target, subKind)
    }

    private func parsePlanSteps(from text: String) -> [PlanStep] {
        var steps: [PlanStep] = []
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            if line.hasPrefix("- [x]") || line.hasPrefix("- [X]") || line.hasPrefix("* [x]") || line.hasPrefix("* [X]") {
                let title = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                if !title.isEmpty { steps.append(PlanStep(title: title, status: "done")) }
            } else if line.hasPrefix("- [/]") || line.hasPrefix("- [~]") {
                let title = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                if !title.isEmpty { steps.append(PlanStep(title: title, status: "in_progress")) }
            } else if line.hasPrefix("- [ ]") || line.hasPrefix("* [ ]") {
                let title = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                if !title.isEmpty { steps.append(PlanStep(title: title, status: "pending")) }
            } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
                let title = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                if !title.isEmpty { steps.append(PlanStep(title: title, status: "pending")) }
            }
        }
        return steps
    }

    private func upsert(_ item: JSON) {
        let itemID = item["id"] as? String ?? UUID().uuidString
        let activeTurn = turnID
        switch item["type"] as? String {
        case "agentMessage":
            guard let text = item["text"] as? String, !text.isEmpty else { return }
            if let exitIndex = messages.lastIndex(where: { $0.kind == .plan && $0.author == "Revisão" && $0.text == text }) {
                let keepId = messages[exitIndex].id
                messages[exitIndex] = Message(id: keepId, author: "WisdAI", text: text, turnId: activeTurn)
                streamedItems[itemID] = keepId
            } else if let existing = streamedItems[itemID], let index = messages.firstIndex(where: { $0.id == existing }) {
                messages[index].text = text
            } else {
                let reply = Message(author: "WisdAI", text: text, turnId: activeTurn)
                streamedItems[itemID] = reply.id
                messages.append(reply)
            }
        case "userMessage":
            return
        case "commandExecution":
            let rawStatus = item["status"] as? String
            let isDone = rawStatus == "completed" || rawStatus == "failed" || rawStatus == "declined"
            let cmd = item["command"] as? String ?? ""
            let aggregated = item["aggregatedOutput"] as? String
            let label = isDone ? "Executado" : "Executando"
            apply(itemID, Message(
                author: "WisdAI",
                text: label,
                kind: .command,
                detail: cmd.isEmpty ? nil : cmd,
                status: statusLabel(rawStatus) ?? (isDone ? "concluído" : "em andamento"),
                exitCode: item["exitCode"] as? Int,
                turnId: activeTurn,
                target: cmd.components(separatedBy: .newlines).first ?? cmd,
                output: (aggregated?.isEmpty == false) ? aggregated : nil,
                subKind: "command"
            ))
        case "fileChange":
            let rawStatus = item["status"] as? String
            let isDone = rawStatus == "completed" || rawStatus == "failed" || rawStatus == "declined"
            let changes = item["changes"] as? [JSON] ?? []
            let summary = fileChangeSummary(changes)
            let verb: String = {
                if summary.subKind == "write" { return isDone ? "Criado" : "Criando" }
                return isDone ? "Editado" : "Editando"
            }()
            let diffOutput = fileChangeText(changes)
            apply(itemID, Message(
                author: "WisdAI",
                text: verb,
                kind: .fileChange,
                status: statusLabel(rawStatus) ?? (isDone ? "concluído" : "em andamento"),
                turnId: activeTurn,
                target: summary.target,
                output: diffOutput.isEmpty ? nil : diffOutput,
                subKind: summary.subKind
            ))
        case "mcpToolCall":
            let rawStatus = item["status"] as? String
            let isDone = rawStatus == "completed" || rawStatus == "failed" || rawStatus == "declined"
            var output = ""
            if let failure = item["error"] as? JSON { output = failure["message"] as? String ?? "Falha na ferramenta." }
            else if let result = item["result"] as? JSON {
                output = (result["content"] as? [JSON] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
            }
            let server = item["server"] as? String ?? ""
            let tool = item["tool"] as? String ?? ""
            let target = server.isEmpty ? tool : "\(server) · \(tool)"
            apply(itemID, Message(
                author: "WisdAI",
                text: isDone ? "Executado" : "Executando",
                kind: .tool,
                detail: target,
                status: statusLabel(rawStatus) ?? (isDone ? "concluído" : "em andamento"),
                turnId: activeTurn,
                target: target,
                output: output.isEmpty ? nil : output,
                subKind: "tool"
            ))
        case "webSearch":
            let query = item["query"] as? String ?? ""
            apply(itemID, Message(
                author: "WisdAI",
                text: "Pesquisado na web",
                kind: .web,
                detail: query,
                status: "concluído",
                turnId: activeTurn,
                target: query,
                subKind: "web"
            ))
        case "plan":
            let text = item["text"] as? String ?? ""
            guard !text.isEmpty else { return }
            let parsed = parsePlanSteps(from: text)
            apply(itemID, Message(
                author: "WisdAI",
                text: text,
                kind: .plan,
                turnId: activeTurn,
                steps: parsed.isEmpty ? nil : parsed
            ))
        case "reasoning":
            let summary = (item["summary"] as? [Any] ?? []).compactMap { $0 as? String }.joined(separator: "\n\n")
            guard !summary.isEmpty else { return }
            apply(itemID, Message(
                author: "WisdAI",
                text: summary,
                kind: .reasoning,
                status: "concluído",
                turnId: activeTurn,
                subKind: "thought"
            ))
        case "enteredReviewMode":
            let target = item["review"] as? String ?? "alterações locais"
            apply(itemID, Message(author: "Revisão", text: "Revisando \(target)", kind: .plan, status: "em andamento", turnId: activeTurn))
        case "exitedReviewMode":
            for index in messages.indices where messages[index].author == "Revisão" && messages[index].status == "em andamento" {
                messages[index].status = "concluído"
            }
            guard let review = item["review"] as? String, !review.isEmpty else { return }
            if !messages.contains(where: { ($0.author == "WisdAI" || $0.author == "WisdCode") && $0.text == review }) {
                apply(itemID, Message(author: "Revisão", text: review, kind: .plan, turnId: activeTurn))
            }
        default:
            return
        }
    }

    private func apply(_ itemID: String, _ entry: Message) {
        if let existing = streamedItems[itemID], let index = messages.firstIndex(where: { $0.id == existing }) {
            var updated = entry
            updated.id = existing
            if updated.output == nil { updated.output = messages[index].output }
            if updated.steps == nil { updated.steps = messages[index].steps }
            messages[index] = updated
        } else {
            var started = entry
            if started.kind == .command, started.status == nil { started.status = "em andamento" }
            streamedItems[itemID] = started.id
            messages.append(started)
        }
        schedulePersistMessages()
    }

    private func appendDelta(_ itemID: String, _ delta: String, author: String, kind: Message.Kind, turnId: String? = nil, subKind: String? = nil) {
        guard !delta.isEmpty else { return }
        if let existing = streamedItems[itemID], let index = messages.firstIndex(where: { $0.id == existing }) {
            messages[index].text += delta
        } else {
            let reply = Message(author: author, text: delta, kind: kind, status: kind == .text ? nil : "em andamento", turnId: turnId, subKind: subKind)
            streamedItems[itemID] = reply.id
            messages.append(reply)
        }
        schedulePersistMessages()
    }

    private func appendOutputDelta(_ itemID: String, _ delta: String) {
        guard !delta.isEmpty else { return }
        if let existing = streamedItems[itemID], let index = messages.firstIndex(where: { $0.id == existing }) {
            messages[index].output = (messages[index].output ?? "") + delta
            schedulePersistMessages()
        }
    }

    private func appendCLIText(_ text: String, key: String, turn: String) {
        if cliText?.key != key {
            flushCLIText()
            cliText = (key, turn, text)
            cliTextFlush = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 120_000_000)
                guard !Task.isCancelled else { return }
                self?.flushCLIText()
            }
        } else {
            cliText?.text += text
        }
    }

    private func flushCLIText() {
        cliTextFlush?.cancel()
        cliTextFlush = nil
        guard let batch = cliText else { return }
        cliText = nil
        appendDelta(batch.key, batch.text, author: "WisdAI", kind: .text, turnId: batch.turn)
    }

    private func historyMessage(_ item: JSON, turnId: String? = nil, skipExitedReview: Bool = false) -> Message? {
        switch item["type"] as? String {
        case "userMessage":
            let raw = (item["content"] as? [JSON] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
            if raw.isEmpty { return nil }
            let text = raw.hasPrefix("Review the current code changes") ? "Revisar alterações locais" : raw
            return Message(author: "Você", text: text, turnId: turnId)
        case "agentMessage":
            return (item["text"] as? String).flatMap { $0.isEmpty ? nil : Message(author: "WisdAI", text: $0, turnId: turnId) }
        case "commandExecution":
            let cmd = item["command"] as? String ?? ""
            let aggregated = item["aggregatedOutput"] as? String
            return Message(
                author: "WisdAI",
                text: "Executado",
                kind: .command,
                detail: cmd.isEmpty ? nil : cmd,
                status: statusLabel(item["status"] as? String) ?? "concluído",
                exitCode: item["exitCode"] as? Int,
                turnId: turnId,
                target: cmd.components(separatedBy: .newlines).first ?? cmd,
                output: (aggregated?.isEmpty == false) ? aggregated : nil,
                subKind: "command"
            )
        case "fileChange":
            let changes = item["changes"] as? [JSON] ?? []
            let diffOutput = fileChangeText(changes)
            guard !diffOutput.isEmpty else { return nil }
            let summary = fileChangeSummary(changes)
            return Message(
                author: "WisdAI",
                text: summary.subKind == "write" ? "Criado" : "Editado",
                kind: .fileChange,
                status: statusLabel(item["status"] as? String) ?? "concluído",
                turnId: turnId,
                target: summary.target,
                output: diffOutput,
                subKind: summary.subKind
            )
        case "reasoning":
            let summary = (item["summary"] as? [Any] ?? []).compactMap { $0 as? String }.joined(separator: "\n\n")
            return summary.isEmpty ? nil : Message(author: "WisdAI", text: summary, kind: .reasoning, status: "concluído", turnId: turnId, subKind: "thought")
        case "plan":
            return (item["text"] as? String).flatMap {
                guard !$0.isEmpty else { return nil }
                let parsed = parsePlanSteps(from: $0)
                return Message(author: "WisdAI", text: $0, kind: .plan, turnId: turnId, steps: parsed.isEmpty ? nil : parsed)
            }
        case "mcpToolCall":
            let server = item["server"] as? String ?? ""
            let tool = item["tool"] as? String ?? ""
            let target = server.isEmpty ? tool : "\(server) · \(tool)"
            return Message(author: "WisdAI", text: "Executado", kind: .tool,
                           detail: target,
                           status: statusLabel(item["status"] as? String) ?? "concluído",
                           turnId: turnId,
                           target: target,
                           subKind: "tool")
        case "enteredReviewMode":
            let target = item["review"] as? String ?? "alterações locais"
            return Message(author: "Revisão", text: "Revisando \(target)", kind: .plan, turnId: turnId)
        case "exitedReviewMode":
            guard !skipExitedReview, let review = item["review"] as? String, !review.isEmpty else { return nil }
            return Message(author: "WisdAI", text: review, turnId: turnId)
        default:
            return nil
        }
    }

    func attachFiles() {
        let picker = NSOpenPanel()
        picker.allowsMultipleSelection = true
        picker.canChooseDirectories = false
        if picker.runModal() == .OK {
            for url in picker.urls {
                do { try attach(url) }
                catch { self.error = error.localizedDescription }
            }
        }
    }

    private func attach(_ url: URL) throws {
        let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .contentTypeKey])
        guard attachments.count < 5, info.isRegularFile == true,
              let size = info.fileSize, size > 0, size <= 10 * 1024 * 1024 else {
            throw CocoaError(.fileReadTooLarge, userInfo: [NSLocalizedDescriptionKey: "Selecione até cinco arquivos de até 10 MB."])
        }
        let input: JSON
        if info.contentType?.conforms(to: .image) == true {
            input = ["type": "localImage", "path": url.path]
        } else if info.contentType?.conforms(to: .audio) == true {
            input = ["type": "localAudio", "path": url.path]
        } else if size <= 64 * 1024, let text = try? String(contentsOf: url, encoding: .utf8),
                  !text.contains("\0") {
            input = ["type": "text", "text": "Arquivo anexado: \(url.lastPathComponent)\n\n\(text)", "textElements": []]
        } else {
            throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey: "Formato indisponível. Use imagem, áudio ou texto UTF-8 de até 64 KB."])
        }
        attachments.append(Attachment(name: url.lastPathComponent, input: input, conversationID: selected,
                                      projectPath: resolvedProjectContext.absoluteDirectoryPath))
    }

    func removeAttachment(_ attachment: Attachment) {
        attachments.removeAll { $0.id == attachment.id }
    }

    func refreshResolvedProjectContext(inspectGit: Bool = true) {
        let dirPath = project?.path ?? conversations.first(where: { $0.id == selected })?.cwd
        let matchedItem = localDataRef?.projects.first(where: {
            guard let dirPath, !dirPath.isEmpty else { return false }
            return $0.matchesPath(dirPath)
        })
        let resolved = ProjectContextResolver.resolve(
            projectID: matchedItem?.id,
            projectName: matchedItem?.name ?? project?.lastPathComponent,
            directoryPath: dirPath,
            additionalPaths: matchedItem?.additionalPaths ?? [],
            configuredProjects: localDataRef?.projects ?? [],
            inspectGit: inspectGit
        )
        self.resolvedProjectContext = resolved
    }

    @discardableResult
    func ensureProject() -> URL {
        if let existing = project { return existing }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let defaultURL = home.appendingPathComponent("WisdAI")
        try? FileManager.default.createDirectory(at: defaultURL, withIntermediateDirectories: true)
        project = defaultURL
        return defaultURL
    }

    func chooseProject() {
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.allowsMultipleSelection = false
        if picker.runModal() == .OK {
            project = picker.url
            newConversation()
        }
    }

    func newConversation() {
        guard !busy else { return }
        if selected != nil && !messages.isEmpty {
            persistCurrentMessages()
        }
        selected = nil
        messages = []
        error = nil
        ChatStorage.shared.setLastSelectedThreadId(nil)
        UserDefaults.standard.removeObject(forKey: "wisdcode.desktop.lastSelectedThread")
    }

    func open(_ conversation: Conversation) {
        unseenCompletedThreads.remove(conversation.id)
        openThread(id: conversation.id, cwd: conversation.cwd)
    }

    func openThread(id: String, cwd: String) {
        guard !handoffPending else { return }
        unseenCompletedThreads.remove(id)
        if let prev = selected, prev != id, !messages.isEmpty {
            persistCurrentMessages()
        }
        temporaryChat = false
        selected = id
        ChatStorage.shared.setLastSelectedThreadId(id)
        UserDefaults.standard.set(id, forKey: "wisdcode.desktop.lastSelectedThread")
        let prevPath = project?.path
        project = cwd.isEmpty ? nil : URL(fileURLWithPath: cwd)
        if prevPath == project?.path {
            refreshResolvedProjectContext(inspectGit: true)
        }
        let cached = ChatStorage.shared.loadMessages(for: id)
        if !cached.isEmpty {
            messages = cached
        } else {
            messages = []
        }
        streamedItems = [:]
        error = nil
        busy = (activeTasks[id] != nil)
        if isBackgroundThread(id) { return }
        request("thread/read", ["threadId": id, "includeTurns": true]) { [weak self] response in
            guard let self, self.selected == id else { return }
            // A local conversation may belong to a different authenticated backend.
            let result = cached.isEmpty ? self.accept(response) : response["result"] as? JSON
            guard let thread = result?["thread"] as? JSON else { return }
            self.loadedHistories.insert(id)
            self.knownLastTurns[id] = (thread["turns"] as? [JSON])?.last?["id"] as? String
            let serverTurns = (thread["turns"] as? [JSON] ?? [])
            if !serverTurns.isEmpty, self.activeTasks[id] == nil {
                let msgs = serverTurns.flatMap { turn -> [Message] in
                    let turnId = turn["id"] as? String
                    let items = turn["items"] as? [JSON] ?? []
                    let hasAgentMessage = items.contains {
                        ($0["type"] as? String) == "agentMessage" && !(($0["text"] as? String) ?? "").isEmpty
                    }
                    return items.compactMap { self.historyMessage($0, turnId: turnId, skipExitedReview: hasAgentMessage) }
                }
                let localMsgs = ChatStorage.shared.loadMessages(for: id)
                let usesHybridOrCLI = self.hasCLIHistory(in: id, messages: localMsgs)
                let localHasReplies = localMsgs.contains { $0.author != "Você" && $0.kind == .text }
                let serverHasReplies = msgs.contains { $0.author != "Você" && $0.kind == .text }
                // Protege o histórico local completo armazenado no SQLite contra sobrescrita por turnos parciais do motor
                let shouldAdoptServer = !msgs.isEmpty && (
                    localMsgs.isEmpty ||
                    (!usesHybridOrCLI && msgs.count > localMsgs.count && (!localHasReplies || serverHasReplies))
                )
                if shouldAdoptServer {
                    self.messages = msgs
                    ChatStorage.shared.saveMessages(msgs, for: id)
                } else {
                    // Repair a cached stream fragment without replacing mixed-provider history.
                    var repaired = localMsgs
                    for reply in msgs where reply.author == "WisdAI" && reply.kind == .text {
                        Self.mergeCompletedAssistantMessage(reply, into: &repaired, appendIfMissing: false)
                    }
                    if zip(repaired, localMsgs).contains(where: { pair in pair.0.text != pair.1.text }) {
                        self.messages = repaired
                        ChatStorage.shared.saveMessages(repaired, for: id)
                    }
                }
            }
        }
    }

    func deleteThread(_ thread: Conversation) {
        guard !accountBusy, activeTasks[thread.id] == nil, !recovery.isRecovering else { return }
        recovery.cancel(thread.id)
        ChatStorage.shared.deleteThread(thread.id)
        self.conversations.removeAll { $0.id == thread.id }
        self.localDataRef?.pinnedThreads.removeAll { $0 == thread.id }
        if self.selected == thread.id {
            self.selected = nil
            self.messages = []
            self.error = nil
            ChatStorage.shared.setLastSelectedThreadId(nil)
            UserDefaults.standard.removeObject(forKey: "wisdcode.desktop.lastSelectedThread")
        }
        if ready {
            request("thread/unsubscribe", ["threadId": thread.id]) { [weak self] response in
                guard let self, self.accept(response) != nil else { return }
                if self.resumed == thread.id { self.resumed = nil }
                self.request("thread/delete", ["threadId": thread.id]) { [weak self] response in
                    guard let self, self.accept(response) != nil else { return }
                    self.recovery.finished(thread.id)
                    self.refresh()
                }
            }
        }
    }

    func renameConversation(_ thread: Conversation, to newTitle: String) {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let idx = conversations.firstIndex(where: { $0.id == thread.id }) {
            conversations[idx].title = trimmed
            ChatStorage.shared.upsertConversation(conversations[idx])
        } else {
            var updated = thread
            updated.title = trimmed
            ChatStorage.shared.upsertConversation(updated)
        }
        if ready {
            request("thread/name/set", ["threadId": thread.id, "name": trimmed]) { [weak self] response in
                _ = self?.accept(response)
            }
        }
    }

    func archiveThreads(_ threads: [Conversation]) {
        guard let first = threads.first else { refresh(); return }
        guard activeTasks[first.id] == nil, !recovery.isRecovering, !accountBusy else {
            error = "Encerre a tarefa de \(first.title) antes de arquivá-la."
            return
        }
        recovery.cancel(first.id)
        request("thread/archive", ["threadId": first.id]) { [weak self] response in
            guard let self, self.accept(response) != nil else { return }
            self.recovery.finished(first.id)
            if self.selected == first.id { self.newConversation() }
            self.archiveThreads(Array(threads.dropFirst()))
        }
    }

    private func isRouteBlockedInRecovery(account: AIAccount, model: String) -> Bool {
        guard account.provider == .openai,
              let sId = account.sessionID,
              let wId = account.workspaceID else { return false }
        let route = "\(sId):\(wId)"
        return recovery.journal.blocked(route) || recovery.journal.blocked("\(route):\(model)")
    }

    private func isAccountRoutable(_ account: AIAccount) -> Bool {
        isAccountExecutableNow(account) && (account.provider != .openai || account.profileDirectory == backendProfile)
    }

    func isAccountExecutableNow(_ account: AIAccount) -> Bool {
        switch account.provider {
        case .openai:
            return account.sessionID != nil
        case .claude:
            return verifiedClaudeCLI != nil && account.id == localDataRef?.aiAccounts.first(where: { $0.provider == .claude })?.id
        case .nvidia:
            return !account.models.isEmpty
        case .apinex:
            return !account.models.isEmpty && AccountKeychain.hasProfileKey(accountID: account.id)
        case .gemini:
            if ProcessInfo.processInfo.processName.contains("Smoke") { return account.supportsExecution }
            let cli = account.cliPath ?? AgentCLIAuthenticator.locateCLI(for: account.provider)
            return cli.map { FileManager.default.isExecutableFile(atPath: $0) } ?? false
        default:
            if ProcessInfo.processInfo.processName.contains("Smoke") { return account.supportsExecution }
            if let cli = account.cliPath ?? AgentCLIAuthenticator.locateCLI(for: account.provider),
               FileManager.default.isExecutableFile(atPath: cli) {
                return true
            }
            let hasKey = (try? AccountKeychain.read(accountID: account.id)) != nil
                || AccountKeychain.readAccountPassword(accountID: account.id) != nil
                || AccountKeychain.readProviderKey(provider: account.provider) != nil
            return hasKey
        }
    }

    struct EditedMessageContext {
        let truncatedMessages: [Message]
        let priorTextMessages: [Message]
        let beforeTurnId: String?
        let editedTitle: String?
    }

    static func prepareContextForEditedMessage(
        in existingMessages: [Message],
        messageID: UUID,
        newText: String
    ) -> EditedMessageContext? {
        let trimmed = newText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let editIndex = existingMessages.firstIndex(where: { $0.id == messageID }),
              existingMessages[editIndex].author == "Você" else {
            return nil
        }
        let preserved = Array(existingMessages[..<editIndex])
        let priorTexts = preserved.filter {
            $0.kind == .text && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let targetTurnId = existingMessages[editIndex...].compactMap(\.turnId).first
        let editedTitle = (editIndex == 0) ? String(trimmed.prefix(48)) : nil
        return EditedMessageContext(
            truncatedMessages: preserved,
            priorTextMessages: priorTexts,
            beforeTurnId: targetTurnId,
            editedTitle: editedTitle
        )
    }

    static func buildPriorConversationContextPrompt(priorMessages: [Message], currentTask: String, isEdit: Bool = true) -> String {
        guard !priorMessages.isEmpty else { return currentTask }
        var lines = ["Contexto da conversa até este ponto:"]
        for msg in priorMessages.suffix(16) {
            let trimmed = msg.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let snippet = trimmed.count > 1200 ? String(trimmed.prefix(1200)) + "…" : trimmed
            lines.append("\(msg.author): \(snippet)")
        }
        lines.append("")
        let label = isEdit
            ? "Mensagem editada do usuário (considere apenas o histórico acima, desconsidere qualquer interação posterior)"
            : "Solicitação atual do usuário"
        lines.append("\(label): \(currentTask)")
        return lines.joined(separator: "\n")
    }

    private func hasCLIHistory(in threadID: String, messages: [Message]) -> Bool {
        conversations.first(where: { $0.id == threadID })?.agyConversationId != nil ||
            messages.contains { $0.author == "Você" && ["cliRequest", "apinexRequest", "nvidiaRequest"].contains($0.subKind ?? "") }
    }

    static func priorMessagesForContinuation(_ messages: [Message], task: String, requestAlreadyInHistory: Bool) -> [Message] {
        let visible = messages.filter {
            $0.kind == .text && ["Você", "WisdAI", "WisdCode"].contains($0.author)
        }
        guard requestAlreadyInHistory,
              let index = visible.lastIndex(where: { $0.author == "Você" }),
              visible[index].text == task || visible[index].text.hasPrefix(task + "\n") else {
            return visible
        }
        return Array(visible[..<index])
    }

    static func mergeCompletedAssistantMessage(_ reply: Message, into messages: inout [Message], appendIfMissing: Bool = true) {
        guard let turnID = reply.turnId, !reply.text.isEmpty else { return }
        let matchesTurn: (Message) -> Bool = {
            $0.turnId == turnID && $0.author == reply.author && $0.kind == .text
        }
        if messages.contains(where: { matchesTurn($0) && $0.text == reply.text }) { return }
        if let index = messages.lastIndex(where: { matchesTurn($0) && !$0.text.isEmpty && reply.text.hasPrefix($0.text) }) {
            messages[index].text = reply.text
        } else if appendIfMissing {
            messages.append(reply)
        }
    }

    @discardableResult
    private func migrateThreadID(from oldId: String, to newId: String, preserveCLISession: Bool = false) -> Bool {
        guard oldId != newId else { return true }
        let currentMessages = self.messages
        let store = ChatStorage.shared
        guard store.saveMessages(currentMessages, for: newId, replacing: oldId) else {
            error = "Não foi possível preservar o histórico na troca. A nova execução foi pausada."
            busy = false
            return false
        }
        var updatedConv: Conversation?
        if let idx = conversations.firstIndex(where: { $0.id == oldId }) {
            var conv = conversations[idx]
            conv.id = newId
            if !preserveCLISession { conv.agyConversationId = nil }
            conv.lastUpdated = Date()
            conversations[idx] = conv
            updatedConv = conv
        }
        if let pinIdx = localDataRef?.pinnedThreads.firstIndex(of: oldId) {
            localDataRef?.pinnedThreads[pinIdx] = newId
        }
        if let updatedConv {
            store.upsertConversation(updatedConv)
        }
        if selected == oldId {
            selected = newId
            ChatStorage.shared.setLastSelectedThreadId(newId)
            UserDefaults.standard.set(newId, forKey: "wisdcode.desktop.lastSelectedThread")
        }
        resumed = newId
        return true
    }

    func editMessageAndResend(messageID: UUID, newText: String) {
        let trimmed = newText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !busy, !accountBusy, !recovery.isRecovering else { return }
        guard activeTasks.count < 5 else {
            error = "Limite de 5 tarefas simultâneas atingido. Aguarde a conclusão de uma tarefa."
            return
        }
        guard let ctx = Self.prepareContextForEditedMessage(in: messages, messageID: messageID, newText: trimmed) else {
            return
        }

        error = nil
        reconcileQuotaAndExpiredLimits()

        var currentAccount = selectedAccount ?? localDataRef?.activeAccount
        var chosenModel = (selectedModel != "auto" ? selectedModel : models.first(where: \.isDefault)?.id ?? models.first?.id) ?? currentAccount?.currentModel ?? "auto"

        if let local = localDataRef, !local.aiAccounts.isEmpty {
            if let best = quotaStore.selectBestRoute(
                preferredAccount: currentAccount,
                preferredModel: automaticModelSelection ? "auto" : chosenModel,
                allAccounts: eligibleAccounts(local.aiAccounts, selected: currentAccount),
                canExecuteAccount: { [weak self] acc in self?.isAccountRoutable(acc) ?? acc.supportsExecution },
                isBlocked: { [weak self] acc, mod in self?.isRouteBlockedInRecovery(account: acc, model: mod) ?? false }
            ) {
                currentAccount = best.account
                chosenModel = best.model
                if best.account.id != selectedAccount?.id || best.model != selectedModel {
                    local.setActiveAccount(id: best.account.id)
                    if let idx = local.aiAccounts.firstIndex(where: { $0.id == best.account.id }),
                       let mIdx = local.aiAccounts[idx].models.firstIndex(of: best.model) {
                        local.aiAccounts[idx].activeModelIndex = mIdx
                    }
                    selectedAccount = local.aiAccounts.first(where: { $0.id == best.account.id }) ?? best.account
                    selectedModel = best.model
                }
            } else {
                error = "Nenhuma conta com capacidade disponível neste momento."
                return
            }
        }

        // Recorta o histórico estritamente até a mensagem editada e insere a versão editada do usuário
        var updatedMessages = ctx.truncatedMessages
        updatedMessages.append(Message(author: "Você", text: trimmed))
        self.messages = updatedMessages
        self.streamedItems = [:]

        let threadId = selected ?? UUID().uuidString
        selected = threadId
        recovery.cancel(threadId)

        if let idx = conversations.firstIndex(where: { $0.id == threadId }) {
            conversations[idx].agyConversationId = nil
            conversations[idx].lastUpdated = Date()
            if let newTitle = ctx.editedTitle, !newTitle.isEmpty {
                conversations[idx].title = newTitle
            }
            ChatStorage.shared.upsertConversation(conversations[idx])
        } else {
            ensureConversationRegistered(id: threadId, title: trimmed, cwd: project?.path ?? "")
        }
        persistCurrentMessages()

        let baseInstruction = trimmed
        let provider = currentAccount?.provider ?? .openai
        let automaticInSandbox = automaticSandboxApproval

        // Para provedores CLI (Gemini/Claude), executeCLITurn injeta automaticamente ctx.priorTextMessages (pois agyConversationId foi limpo).
        if provider == .gemini || provider == .claude || provider.usesHostedTextChat {
            dispatchTurnOnRoute(
                existingThreadId: threadId,
                task: trimmed,
                instruction: baseInstruction,
                account: currentAccount,
                model: chosenModel,
                skipAddingUserMessage: true,
                retryDepth: 0,
                automaticInSandbox: automaticInSandbox
            )
            return
        }

        // Para OpenAI/Codex app-server: tenta reverter no servidor antes do turn editado; caso não aplicável, inicia novo ramo com o contexto até a mensagem editada.
        let dispatchFreshCodexBranch: () -> Void = { [weak self] in
            guard let self else { return }
            let branchInstruction = Self.buildPriorConversationContextPrompt(
                priorMessages: ctx.priorTextMessages,
                currentTask: baseInstruction
            )
            let activeCwd = self.project?.path ?? FileManager.default.homeDirectoryForCurrentUser.path
            let sandbox = ["read-only", "workspace-write", "danger-full-access"][min(max(self.mode, 0), 2)]
            let scope = self.currentProjectWriteScope(activeCwd)
            var params: JSON = ["cwd": activeCwd, "sandbox": sandbox,
                                "approvalPolicy": ProjectWriteScope.codexApprovalPolicy(mode: self.mode, automaticInSandbox: automaticInSandbox, scope: scope)]
            if self.temporaryChat { params["ephemeral"] = true }
            self.busy = true
            self.request("thread/start", params) { [weak self] response in
                guard let self else { return }
                guard let thread = self.accept(response)?["thread"] as? JSON,
                      let newId = thread["id"] as? String else {
                    self.busy = false
                    return
                }
                guard self.migrateThreadID(from: threadId, to: newId) else { return }
                self.dispatchTurnOnRoute(
                    existingThreadId: newId,
                    task: trimmed,
                    instruction: branchInstruction,
                    account: currentAccount,
                    model: chosenModel,
                    skipAddingUserMessage: true,
                    retryDepth: 0,
                    automaticInSandbox: automaticInSandbox
                )
            }
        }

        if ready, !temporaryChat, let beforeTurnId = ctx.beforeTurnId, !beforeTurnId.isEmpty {
            busy = true
            request("thread/revert", ["threadId": threadId, "beforeTurnId": beforeTurnId]) { [weak self] response in
                guard let self else { return }
                if response["error"] == nil {
                    self.resumed = threadId
                    self.dispatchTurnOnRoute(
                        existingThreadId: threadId,
                        task: trimmed,
                        instruction: baseInstruction,
                        account: currentAccount,
                        model: chosenModel,
                        skipAddingUserMessage: true,
                        retryDepth: 0,
                        automaticInSandbox: automaticInSandbox
                    )
                } else {
                    dispatchFreshCodexBranch()
                }
            }
        } else if ready {
            dispatchFreshCodexBranch()
        } else {
            error = "Conectando ao motor WisdAI, tente novamente em instantes."
        }
    }

    func publishExecutionEvent(
        threadId: String,
        turnId: String = "",
        kind: ExecutionEventKind,
        title: String,
        detail: String? = nil,
        filePath: String? = nil,
        lineRange: String? = nil,
        commandLine: String? = nil,
        exitCode: Int? = nil,
        durationSeconds: Double? = nil,
        succeeded: Bool? = nil
    ) {
        let meta = activeTurnMetadataByThread[threadId]
        let agentName = meta?.agentDisplayName ?? activeTasks[threadId]?.accountName ?? selectedAccount?.name ?? "WisdAI"
        let modelID = meta?.modelID ?? activeTasks[threadId]?.modelName ?? selectedModel
        let projName = meta?.projectName ?? resolvedProjectContext.projectName ?? project?.lastPathComponent
        let dir = meta?.workingDirectory ?? resolvedProjectContext.absoluteDirectoryPath ?? project?.path
        let ev = ExecutionEvent(
            conversationID: threadId,
            turnID: turnId,
            projectID: meta?.projectID ?? resolvedProjectContext.projectID,
            projectName: projName,
            workingDirectory: dir,
            agentName: agentName,
            modelID: modelID,
            kind: kind,
            title: title,
            detail: detail,
            filePath: filePath,
            lineRange: lineRange,
            commandLine: commandLine,
            exitCode: exitCode,
            durationSeconds: durationSeconds,
            succeeded: succeeded
        )
        executionEventBus.publish(ev)
    }

    private static func commandLooksLikeTestRun(_ command: String) -> Bool {
        let lower = command.lowercased()
        return lower.contains("test")
            || lower.contains("pytest")
            || lower.contains("vitest")
            || lower.contains("jest")
            || lower.contains("run-state-smoke")
            || lower.contains("run-recovery-smoke")
    }

    private func drainQueuedFollowUpIfAny(for threadId: String) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, self.selected == threadId, !self.busy, !self.accountBusy,
                  self.activeTasks[threadId] == nil,
                  var queue = self.queuedFollowUpInstructionsByThread[threadId], !queue.isEmpty else { return }
            let next = queue.removeFirst()
            self.queuedFollowUpInstructionsByThread[threadId] = queue.isEmpty ? nil : queue
            _ = self.submitUnifiedMessage(
                next.task,
                source: next.source,
                specialistProvider: next.specialistProvider,
                forceReadOnly: next.readOnly,
                enqueueIfBusy: false,
                skipAddingUserMessage: true
            )
        }
    }

    func send(forceReadOnly: Bool = false) {
        let task = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !accountBusy, (!task.isEmpty || !attachments.isEmpty) else { return }

        _ = submitUnifiedMessage(
            task,
            source: .text,
            specialistProvider: nil,
            forceReadOnly: forceReadOnly,
            enqueueIfBusy: false
        )
    }

    @discardableResult
    func submitUnifiedMessage(
        _ rawTask: String,
        source: MessageInputSource,
        specialistProvider: AIProvider? = nil,
        forceReadOnly: Bool = false,
        enqueueIfBusy: Bool = false,
        skipAddingUserMessage: Bool = false
    ) -> UnifiedSubmissionOutcome {
        let task = rawTask.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !handoffPending, !accountBusy, (!task.isEmpty || !attachments.isEmpty) else {
            return .unavailable(reason: "Workspace ocupado no momento ou instrução vazia.")
        }

        if let selected, isBackgroundThread(selected) {
            return .unavailable(reason: "Esta tarefa continua no perfil de origem. Abra outro chat para enviar uma nova solicitação.")
        }
        // Valida imediatamente diretório de projeto associado (nunca dissimular nem usar $HOME quando o diretório não existe!)
        let associatedPath = project?.path ?? conversations.first(where: { $0.id == selected })?.cwd ?? ""
        if !associatedPath.isEmpty {
            let dirCheck = ProjectContextResolver.validateDirectorySync(path: associatedPath)
            if !(dirCheck.exists && dirCheck.accessible) {
                let errText = dirCheck.error ?? "O diretório associado '\(associatedPath)' não existe ou está inacessível."
                error = errText
                messages.append(Message(author: "Sistema", text: "⚠️ \(errText)"))
                persistCurrentMessages()
                publishExecutionEvent(
                    threadId: selected ?? "blocked",
                    kind: .taskBlocked,
                    title: "Diretório do projeto inacessível",
                    detail: errText,
                    filePath: associatedPath,
                    succeeded: false
                )
                return .blockedDirectory(error: errText, directoryPath: associatedPath)
            }
        }
        refreshResolvedProjectContext(inspectGit: false)

        // Roteamento explícito para provedor/agente escolhido quando informado
        if let targetProvider = specialistProvider {
            guard let local = localDataRef else {
                return .unavailable(reason: "Nenhuma conta do agente solicitado está disponível.")
            }
            if let matched = local.aiAccounts.first(where: { $0.provider == targetProvider && $0.supportsExecution }) {
                if selectedAccount?.id != matched.id {
                    local.setActiveAccount(id: matched.id)
                    selectedAccount = matched
                    if targetProvider == .openai {
                        let validOpenAIModels = matched.models.filter { UsageQuotaStore.isModelCompatible($0, with: matched) }
                        self.models = validOpenAIModels.enumerated().map { idx, mid in
                            ModelChoice(id: mid, name: AIProvider.modelDisplayName(for: mid), efforts: ["low", "medium", "high", "xhigh", "ultra"], defaultEffort: "medium", isDefault: idx == 0)
                        }
                        if self.models.isEmpty { self.loadModels() }
                    } else {
                        self.models = matched.models.enumerated().map { idx, mid in
                            ModelChoice(id: mid, name: AIProvider.modelDisplayName(for: mid), efforts: ["default"], defaultEffort: "default", isDefault: idx == 0)
                        }
                    }
                    let chosenValid = UsageQuotaStore.isModelCompatible(matched.currentModel, with: matched)
                        ? matched.currentModel
                        : (matched.models.first ?? targetProvider.defaultModels.first ?? "auto")
                    selectedModel = chosenValid
                }
            } else {
                let msg = "Nenhuma conta \(targetProvider.displayName) autenticada e ativa está disponível no momento."
                return .unavailable(reason: msg)
            }
        }

        // Reconcilia imediatamente limites expirados / renovados antes de decidir para onde rotear
        reconcileQuotaAndExpiredLimits()

        var currentAccount = selectedAccount ?? localDataRef?.activeAccount
        var chosenModel = (selectedModel != "auto" ? selectedModel : models.first(where: \.isDefault)?.id ?? models.first?.id) ?? currentAccount?.currentModel ?? "auto"

        if let local = localDataRef, !local.aiAccounts.isEmpty {
            if let best = quotaStore.selectBestRoute(
                preferredAccount: currentAccount,
                preferredModel: automaticModelSelection ? "auto" : chosenModel,
                allAccounts: eligibleAccounts(local.aiAccounts, selected: currentAccount).filter { specialistProvider == nil || $0.provider == specialistProvider },
                canExecuteAccount: { [weak self] acc in self?.isAccountRoutable(acc) ?? acc.supportsExecution },
                isBlocked: { [weak self] acc, mod in self?.isRouteBlockedInRecovery(account: acc, model: mod) ?? false }
            ) {
                let accountChangedRoute = (best.account.id != currentAccount?.id)
                let modelChangedRoute = (best.model != chosenModel)
                currentAccount = best.account
                chosenModel = best.model
                if accountChangedRoute || modelChangedRoute || best.switchedReason != nil {
                    local.setActiveAccount(id: best.account.id)
                    if let idx = local.aiAccounts.firstIndex(where: { $0.id == best.account.id }),
                       let mIdx = local.aiAccounts[idx].models.firstIndex(of: best.model) {
                        local.aiAccounts[idx].activeModelIndex = mIdx
                    }
                    selectedAccount = local.aiAccounts.first(where: { $0.id == best.account.id }) ?? best.account
                    selectedModel = best.model
                    if let reason = best.switchedReason {
                        messages.append(Message(author: "Sistema", text: "⚡ \(reason)"))
                        persistCurrentMessages()
                    }
                }
            } else if let provider = currentAccount?.provider, provider.usesHostedTextChat {
                let msg = "Nenhum modelo \(provider.displayName) elegível. Confira a chave e escolha um modelo no seletor."
                error = msg
                return .unavailable(reason: msg)
            } else if local.aiAccounts.contains(where: { isAccountExecutableNow($0) }) {
                let resetInfo = quotaStore.earliestRecoveryDate(across: local.aiAccounts).map {
                    " Próxima liberação prevista: \($0.formatted(date: .omitted, time: .shortened))."
                } ?? ""
                let msg = "⏳ Limite atingido em memória para as contas e modelos conectados.\(resetInfo) Aguarde a renovação ou adicione outra conta em Configurações."
                error = msg
                messages.append(Message(author: "Sistema", text: msg))
                persistCurrentMessages()
                return .unavailable(reason: msg)
            } else {
                let msg = "Nenhuma conta com CLI ou sessão autenticada está disponível neste Mac. Conecte uma sessão OpenAI ou CLI Antigravity/Claude em Configurações."
                error = msg
                messages.append(Message(author: "Sistema", text: msg))
                persistCurrentMessages()
                return .unavailable(reason: msg)
            }
        }

        let targetThreadId = selected ?? UUID().uuidString
        let isHostedChat = currentAccount?.provider.usesHostedTextChat == true
        let permissionsMode = (forceReadOnly || isHostedChat) ? 0 : mode
        let sandbox = ["read-only", "workspace-write", "danger-full-access"][min(max(permissionsMode, 0), 2)]
        let effectiveCwd = resolvedProjectContext.absoluteDirectoryPath ?? (associatedPath.isEmpty ? FileManager.default.homeDirectoryForCurrentUser.path : associatedPath)
        let supportsScopedApproval = [.openai, .gemini].contains(currentAccount?.provider ?? .openai)
        let automaticInSandbox = supportsScopedApproval && automaticSandboxApproval
        let approvalPol = ProjectWriteScope.codexApprovalPolicy(mode: permissionsMode, automaticInSandbox: automaticInSandbox,
                                                               scope: currentProjectWriteScope(effectiveCwd))
        let convAgyId = conversations.first(where: { $0.id == targetThreadId })?.agyConversationId

        let metadata = UnifiedMessageMetadata(
            conversationID: targetThreadId,
            projectID: resolvedProjectContext.projectID,
            projectName: resolvedProjectContext.projectName ?? project?.lastPathComponent,
            workspaceID: currentAccount?.workspaceID,
            workingDirectory: effectiveCwd,
            additionalDirectories: resolvedProjectContext.additionalPaths,
            agentID: currentAccount?.id.uuidString ?? "local",
            agentDisplayName: currentAccount?.name ?? "WisdAI",
            providerID: currentAccount?.provider.rawValue ?? "openai",
            accountID: currentAccount?.id,
            modelID: chosenModel,
            reasoningEffort: reasoningLevel.effortValue,
            reasoningEffortTitle: reasoningLevel.title,
            sessionID: convAgyId ?? currentAccount?.sessionID,
            inputSource: source,
            permissionsMode: permissionsMode,
            sandboxPolicy: sandbox,
            approvalPolicy: approvalPol,
            attachments: attachments.map(\.name),
            conversationHistoryCount: messages.count
        )

        if activeHostedChatRequest != nil {
            return .unavailable(reason: "Aguarde a resposta do provedor de chat ou cancele o pedido atual.")
        }

        // Durante tarefa ativa: ou enfileira instrução complementar sem derrubar a atual, ou aplica intervenção
        if busy || (selected != nil && activeTasks[selected!] != nil) {
            if enqueueIfBusy {
                var q = queuedFollowUpInstructionsByThread[targetThreadId] ?? []
                q.append((task: task, source: source, specialistProvider: specialistProvider, readOnly: forceReadOnly || mode == 0))
                queuedFollowUpInstructionsByThread[targetThreadId] = q
                messages.append(Message(author: "Você", text: task))
                persistCurrentMessages()
                executionEventBus.registerTaskMetadata(metadata, prompt: task, queuePosition: q.count)
                publishExecutionEvent(
                    threadId: targetThreadId,
                    kind: .taskQueued,
                    title: "Instrução enfileirada (#\(q.count))",
                    detail: task
                )
                return .queued(metadata: metadata, position: q.count)
            }
            guard !forceReadOnly, mode != 0 else {
                return .unavailable(reason: "Aguarde a tarefa atual para iniciar uma consulta somente leitura.")
            }
            sendIntervention(task)
            return .started(metadata: metadata)
        }

        if activeTasks.count >= 5 {
            let limitErr = "Limite de 5 tarefas simultâneas atingido. Aguarde a conclusão de uma tarefa."
            error = limitErr
            return .unavailable(reason: limitErr)
        }

        // Nunca degradar o modelo escolhido nem mutilar a saída técnica no chat; apenas anexar contexto real do projeto
        var fullInstruction = task
        if forceReadOnly {
            fullInstruction = "[MODO CONSULTA SOMENTE LEITURA: Apenas leia/analise informações; NÃO edite, crie, remova nem modifique arquivos no workspace.]\n\n\(fullInstruction)"
        }
        if !isHostedChat && resolvedProjectContext.hasValidWorkspaceDirectory {
            let rp = resolvedProjectContext
            let gitSummary = rp.isGitRepository
                ? "Git: \(rp.gitRepositoryName ?? rp.projectName ?? "repo") · branch=\(rp.gitBranch ?? "?") · tree=\(rp.gitWorkingTreeStatus ?? "?")"
                : "Git: não inicializado"
            let cfgSummary = rp.projectConfigHighlights.isEmpty ? "nenhum manifesto padrão detectado na raiz" : rp.projectConfigHighlights.joined(separator: ", ")
            let linkedFolders = rp.additionalPaths.isEmpty ? "" : "\n• Pastas vinculadas: \(rp.additionalPaths.joined(separator: ", "))"
            let groundingRule = """
            [Contexto Verificado do Projeto Ativo | Origem: \(source.displayName) | Agente: \(metadata.agentDisplayName) | Modelo: \(chosenModel) | Esforço: \(metadata.reasoningEffortTitle)]
            • Projeto: \(rp.projectName ?? project?.lastPathComponent ?? "Workspace")
            • Diretório absoluto validado: \(rp.absoluteDirectoryPath ?? effectiveCwd)\(linkedFolders)
            • \(gitSummary)
            • Configurações na raiz: \(cfgSummary)
            • Regra de evidência: não peça ao utilizador para colar/compartilhar o repositório; inspecione os ficheiros reais neste diretório usando suas ferramentas e cite apenas caminhos, símbolos, comandos e resultados efetivamente observados.

            Solicitação do utilizador:
            \(fullInstruction)
            """
            fullInstruction = groundingRule
        }

        let initialThreadSelection = selected
        activeTurnMetadataByThread[targetThreadId] = metadata
        executionEventBus.registerTaskMetadata(metadata, prompt: task)
        publishExecutionEvent(
            threadId: targetThreadId,
            kind: .taskReceived,
            title: "Solicitação recebida via \(source.displayName)",
            detail: task
        )

        error = nil
        dispatchTurnOnRoute(
            existingThreadId: initialThreadSelection,
            task: task,
            instruction: fullInstruction,
            account: currentAccount,
            model: chosenModel,
            skipAddingUserMessage: skipAddingUserMessage,
            retryDepth: 0,
            forceReadOnly: forceReadOnly,
            automaticInSandbox: automaticInSandbox
        )

        if let actualThreadId = selected, actualThreadId != targetThreadId {
            activeTurnMetadataByThread[actualThreadId] = metadata
            executionEventBus.registerTaskMetadata(metadata, prompt: task)
            publishExecutionEvent(
                threadId: actualThreadId,
                kind: .taskReceived,
                title: "Solicitação iniciada via \(source.displayName)",
                detail: task
            )
        }

        if let dispatchErr = error, !dispatchErr.isEmpty, !(busy || !activeTasks.isEmpty) {
            return .unavailable(reason: dispatchErr)
        }
        return .started(metadata: metadata)
    }

    private func dispatchTurnOnRoute(
        existingThreadId: String?,
        task: String,
        instruction: String,
        account: AIAccount?,
        model: String,
        skipAddingUserMessage: Bool,
        retryDepth: Int,
        forceReadOnly: Bool = false,
        automaticInSandbox: Bool? = nil
    ) {
        let automaticInSandbox = automaticInSandbox ?? automaticSandboxApproval
        if let account, account.provider == .openai {
            guard account.profileDirectory == backendProfile else {
                error = "Selecione e confirme o perfil ChatGPT desta conta antes do envio."
                busy = false
                return
            }
            if backendProfile != nil {
                guard accountChoices.contains(where: {
                    $0.active && $0.id == account.sessionID && $0.workspaceID == account.workspaceID
                }) else {
                    error = "O motor ainda não confirmou a sessão selecionada. Nenhum pedido foi enviado."
                    busy = false
                    return
                }
            }
        }
        if let account, account.provider.usesHostedTextChat {
            executeHostedChatTurn(threadID: existingThreadId ?? UUID().uuidString, task: task, account: account,
                              model: model, skipAddingUserMessage: skipAddingUserMessage)
            return
        }
        let activeCwd = project?.path ?? FileManager.default.homeDirectoryForCurrentUser.path
        let isGemini = (account?.provider == .gemini) || (account == nil && model.lowercased().contains("gemini"))
        let isClaude = (account?.provider == .claude) || (account == nil && model.lowercased().contains("claude"))

        if isGemini {
            let agyCLI = account?.cliPath ?? AgentCLIAuthenticator.locateCLI(for: .gemini) ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/agy").path
            if FileManager.default.isExecutableFile(atPath: agyCLI) {
                let id = existingThreadId ?? UUID().uuidString
                selected = id
                executeCLITurn(
                    id: id,
                    task: task,
                    instruction: instruction,
                    model: model,
                    projectURL: project,
                    cliPath: agyCLI,
                    skipAddingUserMessage: skipAddingUserMessage,
                    accountID: account?.id,
                    retryDepth: retryDepth,
                    forceReadOnly: forceReadOnly,
                    automaticInSandbox: automaticInSandbox
                )
                return
            }
            if let accID = account?.id {
                quotaStore.markAccountLimited(accountID: accID, models: account?.models ?? [], until: Date().addingTimeInterval(3600), reason: "CLI agy não encontrada neste Mac")
            }
            let threadForFallback = existingThreadId ?? selected ?? UUID().uuidString
            if autoFallbackToNextAccount(forTask: task, onThread: threadForFallback, failedModel: model, limitKind: .account, until: Date().addingTimeInterval(3600), reason: "CLI Antigravity (agy) indisponível", skipAddingUserMessage: true, retryDepth: retryDepth + 1) {
                return
            }
            error = "CLI Antigravity (agy) não encontrada e nenhuma outra conta está disponível."
            busy = false
            return
        } else if isClaude {
            guard let account, isAccountExecutableNow(account) else {
                error = "Conclua o login oficial do Claude Code para executar nesta conta."
                busy = false
                return
            }
            let claudeCLI = verifiedClaudeCLI
            if let cli = claudeCLI, FileManager.default.isExecutableFile(atPath: cli) {
                let id = existingThreadId ?? UUID().uuidString
                selected = id
                executeCLITurn(
                    id: id,
                    task: task,
                    instruction: instruction,
                    model: model,
                    projectURL: project,
                    cliPath: cli,
                    skipAddingUserMessage: skipAddingUserMessage,
                    accountID: account.id,
                    retryDepth: retryDepth,
                    forceReadOnly: forceReadOnly
                )
                return
            }
            error = "A CLI oficial do Claude Code deixou de estar disponível."
            busy = false
            return
        } else if let provider = account?.provider, provider != .openai {
            if let accID = account?.id {
                quotaStore.markAccountLimited(accountID: accID, models: account?.models ?? [], until: Date().addingTimeInterval(3600), reason: "Provedor \(provider.displayName) requer CLI dedicada")
            }
            let threadForFallback = existingThreadId ?? selected ?? UUID().uuidString
            if autoFallbackToNextAccount(forTask: task, onThread: threadForFallback, failedModel: model, limitKind: .account, until: Date().addingTimeInterval(3600), reason: "Motor \(provider.displayName) indisponível", skipAddingUserMessage: true, retryDepth: retryDepth + 1) {
                return
            }
            error = "O provedor \(provider.displayName) não possui CLI executável neste Mac."
            busy = false
            return
        }

        // Garante que somente modelos compatíveis com OpenAI/Codex cheguem ao codex app-server
        let openAIAccountRef = account ?? AIAccount(name: "Codex", provider: .openai)
        let compatibleModels = models.filter { UsageQuotaStore.isModelCompatible($0.id, with: openAIAccountRef) }
        let fallbackOpenAIModel = compatibleModels.first(where: \.isDefault)?.id
            ?? compatibleModels.first?.id
            ?? openAIAccountRef.models.first(where: { UsageQuotaStore.isModelCompatible($0, with: openAIAccountRef) })
            ?? AIProvider.openai.defaultModels.first
            ?? "gpt-6-astra"
        let sanitizedModel: String = {
            if model == "auto" {
                return fallbackOpenAIModel
            }
            if !UsageQuotaStore.isModelCompatible(model, with: openAIAccountRef) {
                return fallbackOpenAIModel
            }
            let lower = model.lowercased()
            if lower.contains("claude") || lower.contains("gemini") || lower.contains("deepseek") || lower.contains("grok") || lower.contains("kimi") {
                return fallbackOpenAIModel
            }
            if !compatibleModels.isEmpty && !compatibleModels.contains(where: { $0.id == model }) {
                return fallbackOpenAIModel
            }
            return model
        }()
        if sanitizedModel != selectedModel {
            selectedModel = sanitizedModel
        }

        // Execução padrão via motor codex app-server
        guard ready else {
            error = "Conectando ao motor WisdAI, tente novamente em instantes."
            return
        }
        busy = true
        error = nil
        streamedItems = [:]
        let priorMessages = Self.priorMessagesForContinuation(messages, task: task, requestAlreadyInHistory: skipAddingUserMessage)
        let carriesCLIHistory = existingThreadId.map { hasCLIHistory(in: $0, messages: messages) } ?? false
        let contextualInstruction = Self.buildPriorConversationContextPrompt(
            priorMessages: priorMessages, currentTask: instruction, isEdit: false
        )

        let startOrResume = { [weak self] in
            guard let self else { return }
            let effectiveMode = forceReadOnly ? 0 : self.mode
            let sandbox = ["read-only", "workspace-write", "danger-full-access"][min(max(effectiveMode, 0), 2)]
            let scope = self.currentProjectWriteScope(activeCwd)
            let safety: JSON = ["cwd": activeCwd, "sandbox": sandbox,
                                "approvalPolicy": ProjectWriteScope.codexApprovalPolicy(mode: effectiveMode, automaticInSandbox: automaticInSandbox, scope: scope)]
            if let existing = existingThreadId, self.resumed == existing {
                self.startTurn(existing, task, instructionOverride: carriesCLIHistory ? contextualInstruction : instruction, modelOverride: sanitizedModel, cwdOverride: activeCwd, skipAddingUserMessage: skipAddingUserMessage, forceReadOnly: forceReadOnly, automaticInSandbox: automaticInSandbox)
                return
            }
            var parameters = safety
            if existingThreadId == nil { parameters["ephemeral"] = self.temporaryChat }
            if let existingThreadId { parameters["threadId"] = existingThreadId }
            self.request(existingThreadId == nil ? "thread/start" : "thread/resume", parameters) { [weak self] response in
                guard let self else { return }
                let handleThreadReady: (JSON) -> Void = { thread in
                    guard let id = thread["id"] as? String else {
                        self.busy = false
                        return
                    }
                    self.error = nil
                    if let existingThreadId, existingThreadId != id {
                        guard self.migrateThreadID(from: existingThreadId, to: id, preserveCLISession: true) else { return }
                    }
                    self.selected = id
                    self.resumed = id
                    self.loadedHistories.insert(id)
                    self.knownLastTurns[id] = (thread["turns"] as? [JSON])?.last?["id"] as? String
                    if !self.conversations.contains(where: { $0.id == id }) {
                        let convTitle = String(task.prefix(32))
                        let newConv = Conversation(id: id, title: convTitle.isEmpty ? "Nova conversa" : convTitle, cwd: activeCwd)
                        self.conversations.insert(newConv, at: 0)
                    }
                    let needsLocalContext = carriesCLIHistory || existingThreadId.map { $0 != id } == true
                    self.startTurn(id, task, instructionOverride: needsLocalContext ? contextualInstruction : instruction, modelOverride: sanitizedModel, cwdOverride: activeCwd, skipAddingUserMessage: skipAddingUserMessage, forceReadOnly: forceReadOnly, automaticInSandbox: automaticInSandbox)
                }
                if let thread = (response["result"] as? JSON)?["thread"] as? JSON {
                    handleThreadReady(thread)
                    return
                }
                // Fallback: if threadId was created locally or under another CLI provider (e.g. Antigravity), start a fresh Codex thread carrying prior context.
                if existingThreadId != nil {
                    var startParams = safety
                    startParams["ephemeral"] = self.temporaryChat
                    self.request("thread/start", startParams) { [weak self] startResp in
                        guard let self else { return }
                        guard let newThread = self.accept(startResp)?["thread"] as? JSON else {
                            self.busy = false
                            return
                        }
                        handleThreadReady(newThread)
                    }
                    return
                }
                _ = self.accept(response)
                self.busy = false
            }
        }

        // Garante que o backend codex esteja na sessão ChatGPT alvo antes de enviar startTurn
        if let targetAcc = account,
           targetAcc.provider == .openai,
           let targetSession = targetAcc.sessionID,
           let targetWorkspace = targetAcc.workspaceID,
           let currentActive = accountChoices.first(where: \.active),
           currentActive.id != targetSession || currentActive.workspaceID != targetWorkspace {
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    self.recovery.transitioning = true
                    defer { self.recovery.transitioning = false }
                    _ = try await self.recoveryRPC("accountSession/switch", [
                        "sessionId": targetSession,
                        "accountId": targetWorkspace,
                        "allowBrowserLogin": false
                    ])
                    let verified = try await self.recoveryRPC("accountSession/list", [:])
                    let catalog = try await self.recoveryRPC("model/list", [:])
                    self.applyRecoverySession(verified, models: Self.parseModels(catalog))
                    self.refreshQuota()
                    startOrResume()
                } catch {
                    self.busy = false
                    self.error = error.localizedDescription
                }
            }
            return
        }

        startOrResume()
    }

    @discardableResult
    func autoFallbackToNextAccount(
        forTask task: String,
        onThread threadId: String,
        failedModel: String? = nil,
        limitKind: ProviderLimit = .account,
        until: Date? = nil,
        reason: String? = nil,
        skipAddingUserMessage: Bool = false,
        retryDepth: Int = 0
    ) -> Bool {
        guard retryDepth < 3, let local = localDataRef else { return false }
        let origin = activeTurnMetadataByThread[threadId] ?? executionEventBus.metadata(for: threadId)
        let originAccountID = activeTasks[threadId]?.accountId ?? origin?.accountID
        let currentAcc = originAccountID.flatMap { id in local.aiAccounts.first { $0.id == id } }
            ?? (selected == threadId ? selectedAccount ?? local.activeAccount : nil)
        guard let currentAcc else { return false }
        let cid = currentAcc.id
        let blockedUntil = until ?? Date().addingTimeInterval(limitKind == .account ? 900 : 300)
        let modelToMark = failedModel ?? currentAcc.currentModel

        if limitKind == .model, !modelToMark.isEmpty && modelToMark != "auto" {
            quotaStore.markModelLimited(
                accountID: cid,
                modelID: modelToMark,
                until: blockedUntil,
                reason: reason ?? "Limite do modelo atingido"
            )
            if let idx = local.aiAccounts.firstIndex(where: { $0.id == cid }),
               let mIdx = local.aiAccounts[idx].models.firstIndex(of: modelToMark) {
                local.markModelExhausted(accountID: cid, modelIndex: mIdx)
            }
        } else {
            quotaStore.markAccountLimited(
                accountID: cid,
                models: currentAcc.models,
                until: blockedUntil,
                reason: reason ?? "Limite da conta atingido"
            )
            local.markAccountExhausted(accountID: cid)
        }


        // The composer and its permissions belong to the selected conversation.
        guard selected == threadId else { return false }
        let refreshedPref = local.aiAccounts.first(where: { $0.id == currentAcc.id })
        guard let next = quotaStore.selectBestRoute(
            preferredAccount: refreshedPref,
            preferredModel: modelToMark,
            allAccounts: eligibleAccounts(local.aiAccounts, selected: selectedAccount),
            canExecuteAccount: { [weak self] acc in self?.isAccountRoutable(acc) ?? acc.supportsExecution },
            isBlocked: { [weak self] acc, mod in self?.isRouteBlockedInRecovery(account: acc, model: mod) ?? false }
        ) else {
            return false
        }

        let previousLabel = currentAcc.name
        local.setActiveAccount(id: next.account.id)
        if let idx = local.aiAccounts.firstIndex(where: { $0.id == next.account.id }),
           let mIdx = local.aiAccounts[idx].models.firstIndex(of: next.model) {
            local.aiAccounts[idx].activeModelIndex = mIdx
        }
        selectedAccount = local.aiAccounts.first(where: { $0.id == next.account.id }) ?? next.account
        selectedModel = next.model

        let modelDisplay = AIProvider.modelDisplayName(for: next.model)
        let remSuffix = quotaStore.remainingPercent(accountID: next.account.id, modelID: next.model).map { " (\($0)% livre)" } ?? ""
        let notice = next.account.id == currentAcc.id
            ? "⚠️ Limite atingido no modelo \(AIProvider.modelDisplayName(for: modelToMark)). Alternando para \(modelDisplay)\(remSuffix)."
            : "⚠️ Limite atingido em \(previousLabel). Alternando automaticamente para \(next.account.name) · \(modelDisplay)\(remSuffix)."
        messages.append(Message(author: "Sistema", text: notice))
        persistCurrentMessages()

        dispatchTurnOnRoute(
            existingThreadId: threadId,
            task: task,
            instruction: task,
            account: selectedAccount,
            model: next.model,
            skipAddingUserMessage: skipAddingUserMessage,
            retryDepth: retryDepth,
            forceReadOnly: origin?.permissionsMode == 0,
            automaticInSandbox: origin?.permissionsMode == 1 && origin?.approvalPolicy == "never"
        )
        return true
    }

    func sendIntervention(_ newInstruction: String) {
        guard activeHostedChatRequest == nil else {
            error = "Aguarde a resposta do provedor de chat ou cancele o pedido atual."
            return
        }
        let task = newInstruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !task.isEmpty else { return }

        let threadId = selected ?? UUID().uuidString
        selected = threadId
        resumed = threadId
        ensureConversationRegistered(id: threadId, title: task, cwd: project?.path ?? "")

        // 1. Imediatamente adiciona a mensagem do usuário ao chat
        messages.append(Message(author: "Você", text: task))
        prompt = ""
        persistCurrentMessages()

        // 2. Coleta o contexto do que estava sendo executado
        let previousTask = activeTasks[threadId]?.prompt ?? messages.last(where: { $0.author == "Você" && $0.text != task })?.text ?? "Tarefa em andamento"
        let recentActions = currentActivitySteps.suffix(4).map { "- \($0.title)\($0.detail != nil ? ": \($0.detail!)" : "")" }.joined(separator: "\n")

        // 3. Adiciona mensagem de feedback imediato de intervenção
        recordActivity(threadId: threadId, note: "Intervenção recebida: avaliando pertinência e contexto...", detail: task, kind: .thinking, appendToTranscript: true)

        // 4. Interrompe o processo ativo anterior de forma limpa
        if let proc = activeCLIProcess {
            proc.terminate()
            activeCLIProcess = nil
        } else if let tId = turnID {
            request("turn/interrupt", ["threadId": threadId, "turnId": tId]) { _ in }
        }
        turnID = nil

        // 5. Monta a instrução adaptativa com contexto prévio e exigência de avaliar pertinência
        let contextualInstruction = """
        [INTERVENÇÃO DO USUÁRIO EM TEMPO REAL]
        O usuário enviou uma nova instrução durante a execução da tarefa anterior.

        • Tarefa anterior que estava em andamento:
        \(previousTask)

        • Ações que você já havia executado ou iniciado:
        \(recentActions.isEmpty ? "(início da tarefa)" : recentActions)

        • Nova mensagem/instrução do usuário:
        "\(task)"

        DIRETRIZ DE EXECUÇÃO:
        1. Avalie cuidadosamente o contexto e a viabilidade da nova solicitação em relação ao que você já estava fazendo.
        2. Analise se a nova instrução é pertinente para o objetivo atual, se deve alterar o rumo, cancelar partes anteriores ou ajustar os próximos passos.
        3. Dê feedback claro ao usuário explicando a sua análise de pertinência e prossiga com a execução adaptada.
        """

        var routedAccount = selectedAccount ?? localDataRef?.activeAccount
        var routedModel = (selectedModel != "auto" ? selectedModel : models.first(where: \.isDefault)?.id ?? models.first?.id) ?? routedAccount?.currentModel ?? "auto"
        if let local = localDataRef, !local.aiAccounts.isEmpty,
           let best = quotaStore.selectBestRoute(
               preferredAccount: routedAccount,
               preferredModel: routedModel,
               allAccounts: eligibleAccounts(local.aiAccounts, selected: selectedAccount),
               canExecuteAccount: { [weak self] acc in self?.isAccountRoutable(acc) ?? acc.supportsExecution },
               isBlocked: { [weak self] acc, mod in self?.isRouteBlockedInRecovery(account: acc, model: mod) ?? false }
           ) {
            routedAccount = best.account
            routedModel = best.model
            selectedAccount = best.account
            selectedModel = best.model
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self else { return }
            self.dispatchTurnOnRoute(
                existingThreadId: threadId,
                task: task,
                instruction: contextualInstruction,
                account: routedAccount,
                model: routedModel,
                skipAddingUserMessage: true,
                retryDepth: 0
            )
        }
    }

    func interrupt() {
        if hostedHandoffToken != nil { return }
        if let handoff = providerHandoff, handoff.source.threadId == selected {
            providerHandoff = nil
            queuedFollowUpInstructionsByThread.removeValue(forKey: handoff.source.threadId)
            if activeTasks[handoff.source.threadId] == nil { busy = false; resetActivityState() }
            return
        }
        if let handoff = modelHandoff, handoff.checkpoint.threadID == selected {
            modelHandoff = nil
            queuedFollowUpInstructionsByThread.removeValue(forKey: handoff.checkpoint.threadID)
            return
        }
        if let selected, let parked = backgroundBackends.values.first(where: { $0.threads.contains(selected) }),
           let turn = activeTasks[selected]?.turnId {
            counter += 1
            try? writeDirect(["id": counter, "method": "turn/interrupt",
                              "params": ["threadId": selected, "turnId": turn]], to: parked.input)
            return
        }
        let tid = selected ?? activeTasks.keys.first
        if let tid {
            queuedFollowUpInstructionsByThread.removeValue(forKey: tid)
            publishExecutionEvent(
                threadId: tid,
                turnId: turnID ?? "",
                kind: .taskCancelled,
                title: "Tarefa cancelada",
                detail: "Interrompida pelo utilizador"
            )
        }
        if let remote = activeHostedChatRequest, let tid, remote.threadID == tid {
            remote.task.cancel()
            activeHostedChatRequest = nil
            activeTasks.removeValue(forKey: tid)
            turnID = nil
            busy = false
            resetActivityState()
            return
        }
        if let proc = activeCLIProcess {
            proc.terminate()
            activeCLIProcess = nil
            if let tid {
                activeTasks.removeValue(forKey: tid)
            }
            busy = false
            resetActivityState()
            return
        }
        resetActivityState()
        guard let selected, let turnID else { return }
        request("turn/interrupt", ["threadId": selected, "turnId": turnID]) { [weak self] response in
            _ = self?.accept(response)
        }
    }

    private func cliToolMessage(
        toolName: String,
        params: JSON,
        toolOutput: String?,
        duration: Double?,
        isDone: Bool,
        turnId: String
    ) -> Message {
        let lower = toolName.lowercased()
        let pathParam = (params["Path"] as? String)
            ?? (params["path"] as? String)
            ?? (params["AbsolutePath"] as? String)
            ?? (params["TargetFile"] as? String)
            ?? (params["DirectoryPath"] as? String)
            ?? ""
        let basename = pathParam.isEmpty ? "" : URL(fileURLWithPath: pathParam).lastPathComponent
        let cleanOutput = toolOutput?.trimmingCharacters(in: .whitespacesAndNewlines)
        let status = isDone ? "concluído" : "em andamento"

        if lower == "run_command" || lower == "command_status" || lower == "send_command_input" {
            let cmd = (params["CommandLine"] as? String)
                ?? (params["command"] as? String)
                ?? (params["Input"] as? String)
                ?? toolName
            let firstLine = cmd.components(separatedBy: .newlines).first ?? cmd
            let shortCmd = firstLine.count > 72 ? String(firstLine.prefix(69)) + "…" : firstLine
            return Message(
                author: "WisdAI",
                text: isDone ? "Executado" : "Executando",
                kind: .command,
                detail: cmd,
                status: status,
                turnId: turnId,
                target: shortCmd,
                output: (cleanOutput?.isEmpty == false) ? cleanOutput : nil,
                durationSeconds: duration,
                subKind: "command"
            )
        }

        if lower == "read_file" || lower == "view_file" || lower == "view_file_outline" || lower == "view_code_item" {
            var lineTag = ""
            if let s = params["StartLine"] as? Int, let e = params["EndLine"] as? Int {
                lineTag = "#L\(s)-\(e)"
            } else if let s = params["StartLine"] as? Int {
                lineTag = "#L\(s)"
            }
            let targetLabel = (basename.isEmpty ? "arquivo" : basename) + lineTag
            let fullDetail = pathParam.isEmpty ? nil : (pathParam + lineTag)
            return Message(
                author: "WisdAI",
                text: isDone ? "Analisado" : "Analisando",
                kind: .fileChange,
                detail: fullDetail,
                status: status,
                turnId: turnId,
                target: targetLabel,
                output: (cleanOutput?.isEmpty == false) ? cleanOutput : nil,
                durationSeconds: duration,
                subKind: "read"
            )
        }

        if lower.contains("write") || lower == "write_to_file" {
            let targetLabel = basename.isEmpty ? "arquivo" : basename
            return Message(
                author: "WisdAI",
                text: isDone ? "Criado" : "Criando",
                kind: .fileChange,
                detail: pathParam.isEmpty ? nil : pathParam,
                status: status,
                turnId: turnId,
                target: targetLabel,
                output: (cleanOutput?.isEmpty == false) ? cleanOutput : nil,
                durationSeconds: duration,
                subKind: "write"
            )
        }

        if lower.contains("edit") || lower.contains("replace") || lower == "sed_file" {
            let targetLabel = basename.isEmpty ? "arquivo" : basename
            return Message(
                author: "WisdAI",
                text: isDone ? "Editado" : "Editando",
                kind: .fileChange,
                detail: pathParam.isEmpty ? nil : pathParam,
                status: status,
                turnId: turnId,
                target: targetLabel,
                output: (cleanOutput?.isEmpty == false) ? cleanOutput : nil,
                durationSeconds: duration,
                subKind: "edit"
            )
        }

        if lower == "list_dir" {
            let targetLabel = basename.isEmpty ? "." : "\(basename)/"
            return Message(
                author: "WisdAI",
                text: isDone ? "Listado" : "Listando",
                kind: .fileChange,
                detail: pathParam.isEmpty ? nil : pathParam,
                status: status,
                turnId: turnId,
                target: targetLabel,
                output: (cleanOutput?.isEmpty == false) ? cleanOutput : nil,
                durationSeconds: duration,
                subKind: "list"
            )
        }

        if lower == "find_by_name" || lower == "grep_search" {
            let query = (params["Query"] as? String)
                ?? (params["query"] as? String)
                ?? (params["Pattern"] as? String)
                ?? (params["pattern"] as? String)
                ?? targetFallback(params)
            let verb = lower == "grep_search"
                ? (isDone ? "Pesquisado no código" : "Buscando no código")
                : (isDone ? "Localizados" : "Localizando")
            return Message(
                author: "WisdAI",
                text: verb,
                kind: .fileChange,
                detail: query.isEmpty ? nil : query,
                status: status,
                turnId: turnId,
                target: query.isEmpty ? "arquivos" : query,
                output: (cleanOutput?.isEmpty == false) ? cleanOutput : nil,
                durationSeconds: duration,
                subKind: "search"
            )
        }

        if lower.contains("search") || lower.contains("browser") || lower.contains("url") {
            let target = (params["query"] as? String)
                ?? (params["Query"] as? String)
                ?? (params["Url"] as? String)
                ?? (params["url"] as? String)
                ?? toolName
            let verb = (lower.contains("read_url") || lower.contains("browser"))
                ? (isDone ? "Página acessada" : "Acessando página")
                : (isDone ? "Pesquisado na web" : "Pesquisando na web")
            return Message(
                author: "WisdAI",
                text: verb,
                kind: .web,
                detail: target,
                status: status,
                turnId: turnId,
                target: target,
                output: (cleanOutput?.isEmpty == false) ? cleanOutput : nil,
                durationSeconds: duration,
                subKind: "web"
            )
        }

        let summaryTarget = basename.isEmpty ? toolName : basename
        return Message(
            author: "WisdAI",
            text: isDone ? "Concluído" : "Executando",
            kind: .tool,
            detail: pathParam.isEmpty ? nil : pathParam,
            status: status,
            turnId: turnId,
            target: summaryTarget,
            output: (cleanOutput?.isEmpty == false) ? cleanOutput : nil,
            durationSeconds: duration,
            subKind: "tool"
        )
    }

    private func targetFallback(_ params: JSON) -> String {
        if let dir = params["SearchDirectory"] as? String ?? params["SearchPath"] as? String {
            return URL(fileURLWithPath: dir).lastPathComponent
        }
        return ""
    }

    private func publishCLIToolExecutionEvent(
        threadId: String,
        turnId: String,
        toolName: String,
        params: JSON,
        msg: Message,
        isDone: Bool,
        duration: Double?,
        toolOutput: String?
    ) {
        let lower = toolName.lowercased()
        let pathParam = (params["Path"] as? String)
            ?? (params["path"] as? String)
            ?? (params["AbsolutePath"] as? String)
            ?? (params["TargetFile"] as? String)
            ?? (params["DirectoryPath"] as? String)
        var lineRange: String? = nil
        if let s = params["StartLine"] as? Int, let e = params["EndLine"] as? Int {
            lineRange = "#L\(s)-\(e)"
        } else if let s = params["StartLine"] as? Int {
            lineRange = "#L\(s)"
        }

        if lower == "run_command" || lower == "command_status" || lower == "send_command_input" {
            let cmd = (params["CommandLine"] as? String)
                ?? (params["command"] as? String)
                ?? (params["Input"] as? String)
                ?? msg.detail
                ?? toolName
            let isTestCmd = Self.commandLooksLikeTestRun(cmd)
            publishExecutionEvent(
                threadId: threadId,
                turnId: turnId,
                kind: isDone ? .commandCompleted : .commandStarted,
                title: isDone ? "Comando concluído: \(msg.target ?? cmd)" : "Executando comando: \(msg.target ?? cmd)",
                detail: cmd,
                commandLine: cmd,
                durationSeconds: duration,
                succeeded: isDone ? !(toolOutput?.lowercased().contains("exit code") ?? false && toolOutput?.lowercased().contains("exited with code 0") == false) : nil
            )
            if isTestCmd {
                let testPassed: Bool? = isDone
                    ? !((toolOutput?.lowercased().contains("fail") ?? false) || (toolOutput?.lowercased().contains("error:") ?? false))
                    : nil
                publishExecutionEvent(
                    threadId: threadId,
                    turnId: turnId,
                    kind: isDone ? .testCompleted : .testStarted,
                    title: isDone ? "Testes finalizados" : "Executando testes",
                    detail: cmd,
                    commandLine: cmd,
                    durationSeconds: duration,
                    succeeded: testPassed
                )
            }
            return
        }

        if lower == "read_file" || lower == "view_file" || lower == "view_file_outline" || lower == "view_code_item" || lower == "list_dir" || lower == "find_by_name" || lower == "grep_search" {
            if isDone && !(pathParam ?? "").isEmpty {
                publishExecutionEvent(
                    threadId: threadId,
                    turnId: turnId,
                    kind: .fileRead,
                    title: "Lido: \(msg.target ?? pathParam!)",
                    detail: msg.detail,
                    filePath: pathParam,
                    lineRange: lineRange,
                    durationSeconds: duration,
                    succeeded: true
                )
            } else {
                publishExecutionEvent(
                    threadId: threadId,
                    turnId: turnId,
                    kind: isDone ? .toolCompleted : .toolStarted,
                    title: "\(msg.text) \(msg.target ?? toolName)",
                    detail: msg.detail,
                    filePath: pathParam,
                    lineRange: lineRange,
                    durationSeconds: duration,
                    succeeded: isDone ? true : nil
                )
            }
            return
        }

        if lower.contains("write") || lower.contains("edit") || lower.contains("replace") || lower == "sed_file" {
            if isDone {
                publishExecutionEvent(
                    threadId: threadId,
                    turnId: turnId,
                    kind: .fileModified,
                    title: "Modificado: \(msg.target ?? (pathParam ?? toolName))",
                    detail: msg.detail,
                    filePath: pathParam,
                    durationSeconds: duration,
                    succeeded: true
                )
            } else {
                publishExecutionEvent(
                    threadId: threadId,
                    turnId: turnId,
                    kind: .toolStarted,
                    title: "Editando \(msg.target ?? toolName)",
                    detail: msg.detail,
                    filePath: pathParam
                )
            }
            return
        }

        publishExecutionEvent(
            threadId: threadId,
            turnId: turnId,
            kind: isDone ? .toolCompleted : .toolStarted,
            title: "\(msg.text) \(msg.target ?? toolName)",
            detail: msg.detail,
            filePath: pathParam,
            durationSeconds: duration,
            succeeded: isDone ? true : nil
        )
    }

    func handleCLILine(_ line: String, threadId: String, turnId: String) {
        guard self.turnID == turnId || self.activeTasks[threadId]?.turnId == turnId else { return }
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        // Compatibilidade com CLI Claude (--output-format stream-json --verbose)
        if trimmed.hasPrefix("{"),
           let data = trimmed.data(using: .utf8),
           let json = (try? JSONSerialization.jsonObject(with: data)) as? JSON,
           json["event"] as? String == nil,
           let claudeType = json["type"] as? String {
            switch claudeType {
            case "system":
                guard json["subtype"] as? String == "init" else { return }
                if cliContinuationTurnID == turnId, selected == threadId {
                    cliContinuationTurnID = nil
                    messages.append(Message(author: "Sistema", text: "Tarefa retomada com \(json["model"] as? String ?? activeCLITurnModel) (Claude Code) neste chat."))
                    persistCurrentMessages()
                }
                publishExecutionEvent(threadId: threadId, turnId: turnId, kind: .agentConnected, title: "Claude Code CLI conectado")
                recordActivity(threadId: threadId, note: "Claude Code conectado ao workspace…", detail: project?.lastPathComponent, kind: .thinking)
            case "stream_event":
                guard json["parent_tool_use_id"] as? String == nil, let event = json["event"] as? JSON else { return }
                if event["type"] as? String == "message_start", let message = event["message"] as? JSON {
                    claudeMessageID = message["id"] as? String ?? ""
                } else if event["type"] as? String == "content_block_delta",
                          let index = event["index"] as? Int, let delta = event["delta"] as? JSON,
                          delta["type"] as? String == "text_delta", let text = delta["text"] as? String, !text.isEmpty {
                    appendCLIText(text, key: "\(turnId)-claude-\(claudeMessageID)-\(index)", turn: turnId)
                    if currentActivityNote != "Escrevendo resposta…" {
                        recordActivity(threadId: threadId, note: "Escrevendo resposta…", kind: .response)
                    }
                }
            case "assistant":
                guard json["parent_tool_use_id"] as? String == nil else { return }
                flushCLIText()
                if let msgObj = json["message"] as? JSON,
                   let blocks = msgObj["content"] as? [JSON] {
                    for (idx, block) in blocks.enumerated() {
                        let bType = block["type"] as? String ?? ""
                        if bType == "text", let txt = block["text"] as? String, !txt.isEmpty {
                            let messageID = msgObj["id"] as? String ?? claudeMessageID
                            apply("\(turnId)-claude-\(messageID)-\(idx)", Message(author: "WisdAI", text: txt, turnId: turnId))
                            recordActivity(threadId: threadId, note: "Escrevendo resposta…", kind: .response)
                        } else if bType == "tool_use" {
                            let tName = block["name"] as? String ?? "tool"
                            let tInput = block["input"] as? JSON ?? [:]
                            let msg = cliToolMessage(toolName: tName, params: tInput, toolOutput: nil, duration: nil, isDone: false, turnId: turnId)
                            apply("\(turnId)-ctool-\(idx)", msg)
                            publishCLIToolExecutionEvent(threadId: threadId, turnId: turnId, toolName: tName, params: tInput, msg: msg, isDone: false, duration: nil, toolOutput: nil)
                        }
                    }
                    persistCurrentMessages()
                }
            case "result":
                flushCLIText()
                let isErr = json["is_error"] as? Bool == true
                claudeResultSucceeded = !isErr && json["subtype"] as? String == "success"
                if isErr, let errors = json["errors"] as? [String], !errors.isEmpty {
                    cliExecutionError = errors.joined(separator: "\n")
                }
                if let resText = json["result"] as? String, !resText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    if isErr {
                        self.cliExecutionError = resText
                        recordCLILimitIfMatched(resText, threadId: threadId)
                    } else if !messages.contains(where: { $0.turnId == turnId && $0.kind == .text && !$0.text.isEmpty }) {
                        messages.append(Message(author: "WisdAI", text: resText, kind: .text, turnId: turnId))
                        persistCurrentMessages()
                    }
                }
                completeActivityStep(threadId: threadId)
                resetActivityState()
            default:
                break
            }
            return
        }

        if trimmed.hasPrefix("{"),
           let data = trimmed.data(using: .utf8),
           let json = (try? JSONSerialization.jsonObject(with: data)) as? JSON,
           let event = json["event"] as? String {

            switch event {
            case "init":
                if let convId = json["conversation_id"] as? String, !convId.isEmpty {
                    if let idx = self.conversations.firstIndex(where: { $0.id == threadId }) {
                        self.conversations[idx].agyConversationId = convId
                        ChatStorage.shared.upsertConversation(self.conversations[idx])
                    }
                }
                if cliContinuationTurnID == turnId, selected == threadId {
                    cliContinuationTurnID = nil
                    messages.append(Message(author: "Sistema", text: "Tarefa retomada com \(activeCLITurnModel) (Antigravity) neste chat."))
                    persistCurrentMessages()
                }
                publishExecutionEvent(
                    threadId: threadId,
                    turnId: turnId,
                    kind: .agentConnected,
                    title: "Agente conectado",
                    detail: project?.path
                )
                recordActivity(threadId: threadId, note: "Lendo contexto e planejando ações…", detail: project?.lastPathComponent, kind: .thinking)

            case "step_update":
                guard let update = json["step_update"] as? JSON else { return }
                let stepIndex = update["step_index"] as? Int ?? 0
                let stepType = update["step_type"] as? String ?? ""
                let state = update["state"] as? String ?? ""
                let duration = update["duration_seconds"] as? Double
                if stepType != "agent_response" { flushCLIText() }

                if stepType == "thinking" || stepType == "thought" || stepType == "reasoning" {
                    let thoughtText = (update["thinking_delta"] as? String)
                        ?? (update["thought_delta"] as? String)
                        ?? (update["reasoning_delta"] as? String)
                        ?? (update["thought"] as? String)
                        ?? (update["text_delta"] as? String)
                        ?? ""
                    let thoughtKey = "\(turnId)-thought-\(stepIndex)"
                    if !thoughtText.isEmpty {
                        appendDelta(thoughtKey, thoughtText, author: "WisdAI", kind: .reasoning, turnId: turnId, subKind: "thought")
                    }
                    if state == "DONE", let idx = messages.firstIndex(where: { $0.id == streamedItems[thoughtKey] }) {
                        messages[idx].status = "concluído"
                        messages[idx].durationSeconds = duration
                        persistCurrentMessages()
                    } else if currentActivityNote != "Raciocinando sobre a solução…" {
                        recordActivity(threadId: threadId, note: "Raciocinando sobre a solução…", kind: .thinking)
                    }
                    return
                }

                if stepType == "tool" {
                    let toolName = update["tool_name"] as? String ?? "ferramenta"
                    let toolInfo = update["tool_info"] as? JSON
                    let params = toolInfo?["parameters"] as? JSON ?? [:]
                    let toolOutput = toolInfo?["output"] as? String

                    if toolName == "update_focus" {
                        if let focus = params["focus"] as? String, !focus.isEmpty {
                            recordActivity(threadId: threadId, note: focus, kind: .thinking)
                        }
                        return
                    }

                    if toolName == "update_steps" || toolName == "TodoWrite" {
                        let rawSteps = (params["steps"] as? [JSON]) ?? (params["todos"] as? [JSON]) ?? []
                        let parsed = rawSteps.compactMap { item -> PlanStep? in
                            guard let title = (item["title"] as? String) ?? (item["content"] as? String), !title.isEmpty else { return nil }
                            let st = (item["status"] as? String) ?? "pending"
                            return PlanStep(title: title, status: st)
                        }
                        if !parsed.isEmpty {
                            let planKey = "\(turnId)-plan"
                            apply(planKey, Message(
                                author: "WisdAI",
                                text: "Etapas",
                                kind: .plan,
                                status: state == "DONE" ? "concluído" : "em andamento",
                                turnId: turnId,
                                steps: parsed
                            ))
                            persistCurrentMessages()
                        }
                        return
                    }

                    let stepKey = "\(turnId)-tool-\(stepIndex)"
                    let isDone = (state == "DONE")
                    let msg = cliToolMessage(
                        toolName: toolName,
                        params: params,
                        toolOutput: toolOutput,
                        duration: duration,
                        isDone: isDone,
                        turnId: turnId
                    )
                    apply(stepKey, msg)
                    persistCurrentMessages()
                    publishCLIToolExecutionEvent(
                        threadId: threadId,
                        turnId: turnId,
                        toolName: toolName,
                        params: params,
                        msg: msg,
                        isDone: isDone,
                        duration: duration,
                        toolOutput: toolOutput
                    )

                    if !isDone {
                        let liveNote = [msg.text, msg.target].compactMap { $0 }.joined(separator: " ")
                        let activityKind: TaskActivityStep.StepKind = {
                            switch msg.kind {
                            case .command: return .command
                            case .fileChange: return .fileChange
                            case .web: return .search
                            default: return .tool
                            }
                        }()
                        recordActivity(threadId: threadId, note: liveNote + "…", detail: msg.detail, kind: activityKind)
                    } else {
                        completeActivityStep(threadId: threadId)
                        recordActivity(threadId: threadId, note: "Avaliando resultados e próximos passos…", kind: .thinking)
                    }
                } else if stepType == "agent_response" {
                    let delta = update["text_delta"] as? String ?? ""
                    let thoughtDelta = (update["thinking_delta"] as? String)
                        ?? (update["thought_delta"] as? String)
                        ?? (update["reasoning_delta"] as? String)
                        ?? (update["thought"] as? String)
                        ?? ""
                    let usage = update["usage"] as? JSON
                    let thinkingTokens = usage?["thinking_tokens"] as? Int ?? 0
                    if let usage, state == "DONE" {
                        recordCLITokenUsage(stepKey: "\(turnId)-\(stepIndex)", usage: usage)
                    }

                    let thoughtKey = "\(turnId)-thought-\(stepIndex)"
                    let respKey = "\(turnId)-resp-\(stepIndex)"

                    if !thoughtDelta.isEmpty {
                        appendDelta(thoughtKey, thoughtDelta, author: "WisdAI", kind: .reasoning, turnId: turnId, subKind: "thought")
                        if state == "DONE", let idx = messages.firstIndex(where: { $0.id == streamedItems[thoughtKey] }) {
                            messages[idx].status = "concluído"
                            messages[idx].durationSeconds = duration
                        }
                    }

                    if !delta.isEmpty {
                        appendCLIText(delta, key: respKey, turn: turnId)
                        if currentActivityNote != "Escrevendo resposta…" {
                            recordActivity(threadId: threadId, note: "Escrevendo resposta…", kind: .response)
                        }
                        if state == "DONE" {
                            flushCLIText()
                            persistCurrentMessages()
                        }
                    } else if thoughtDelta.isEmpty {
                        if state == "ACTIVE" {
                            recordActivity(threadId: threadId, note: "Pensando…", kind: .thinking)
                        } else if state == "DONE", streamedItems[respKey] == nil {
                            if thinkingTokens > 0 || (duration ?? 0) >= 0.8 {
                                let info = thinkingTokens > 0 ? "\(thinkingTokens) tokens de raciocínio utilizados antes da próxima etapa." : "Análise concluída."
                                apply(thoughtKey, Message(
                                    author: "WisdAI",
                                    text: info,
                                    kind: .reasoning,
                                    status: "concluído",
                                    turnId: turnId,
                                    durationSeconds: duration,
                                    subKind: "thought"
                                ))
                                persistCurrentMessages()
                            }
                        }
                    }
                }

            case "error":
                let errText = ((json["error"] as? JSON)?["message"] as? String)
                    ?? (json["message"] as? String)
                    ?? trimmed
                self.cliExecutionError = errText
                recordCLILimitIfMatched(errText, threadId: threadId)

            case "result":
                flushCLIText()
                let res = json["result"] as? JSON
                let status = (res?["status"] as? String ?? "").uppercased()
                antigravityFinishReason = res?["finished_reason"] as? String
                if let usage = res?["usage"] as? JSON {
                    recordCLITokenUsage(stepKey: "\(turnId)-result", usage: usage, incrementRequest: true)
                } else if let accID = activeCLITurnAccountID ?? selectedAccount?.id ?? localDataRef?.activeAccount?.id {
                    quotaStore.recordTokenUsage(accountID: accID, modelID: activeCLITurnModel, tokens: 0, incrementRequest: true)
                }

                if !status.isEmpty && status != "SUCCESS" {
                    let errMsg = ((res?["error"] as? JSON)?["message"] as? String)
                        ?? (res?["error"] as? String)
                        ?? (res?["message"] as? String)
                        ?? (res?["response"] as? String)
                        ?? trimmed
                    self.cliExecutionError = errMsg
                    recordCLILimitIfMatched(errMsg, threadId: threadId)
                }

                if cliDetectedLimit == nil,
                   let finalResp = res?["response"] as? String,
                   !finalResp.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let hasTurnText = messages.contains(where: { $0.turnId == turnId && $0.kind == .text && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
                    if !hasTurnText {
                        messages.append(Message(author: "WisdAI", text: finalResp, kind: .text, turnId: turnId))
                        persistCurrentMessages()
                    }
                }
                completeActivityStep(threadId: threadId)
                resetActivityState()

            default:
                break
            }
            return
        }

        // Verifica linhas de erro em texto puro emitidas pela CLI (ex: HTTP 429 / ResourceExhausted)
        let lowerLine = trimmed.lowercased()
        let looksLikeStderrError = lowerLine.hasPrefix("error")
            || lowerLine.hasPrefix("rpc error")
            || lowerLine.hasPrefix("api error")
            || lowerLine.hasPrefix("failed")
            || lowerLine.contains("resource_exhausted")
            || lowerLine.contains("status: 429")
            || lowerLine.contains("http 429")
        if looksLikeStderrError {
            self.cliExecutionError = trimmed
            recordCLILimitIfMatched(trimmed, threadId: threadId)
            return
        }

        appendDelta("\(turnId)-plain", line + "\n", author: "WisdAI", kind: .text, turnId: turnId)
        if currentActivityNote != "Escrevendo resposta…" {
            recordActivity(threadId: threadId, note: "Escrevendo resposta…", kind: .response)
        }
    }

    private func recordCLITokenUsage(stepKey: String, usage: JSON, incrementRequest: Bool = false) {
        guard let accID = activeCLITurnAccountID ?? selectedAccount?.id ?? localDataRef?.activeAccount?.id else { return }
        let total = (usage["total_tokens"] as? Int)
            ?? ((usage["input_tokens"] as? Int ?? 0) + (usage["output_tokens"] as? Int ?? 0) + (usage["thinking_tokens"] as? Int ?? 0))
        // Evita dupla contagem quando result soma os tokens dos steps já registrados
        if stepKey.hasSuffix("-result") {
            let alreadyCounted = cliStepTokenCounts.values.reduce(0, +)
            let delta = max(0, total - alreadyCounted)
            quotaStore.recordTokenUsage(accountID: accID, modelID: activeCLITurnModel, tokens: delta, incrementRequest: incrementRequest)
            return
        }
        let prev = cliStepTokenCounts[stepKey] ?? 0
        let delta = max(0, total - prev)
        cliStepTokenCounts[stepKey] = max(prev, total)
        quotaStore.recordTokenUsage(accountID: accID, modelID: activeCLITurnModel, tokens: delta, incrementRequest: incrementRequest)
    }

    private func recordCLILimitIfMatched(_ text: String, threadId: String) {
        let lower = text.lowercased()
        let isLimit = lower.contains("429")
            || lower.contains("resource_exhausted")
            || lower.contains("rate limit")
            || lower.contains("rate_limit")
            || lower.contains("ratelimit")
            || lower.contains("usage limit")
            || lower.contains("insufficient_quota")
            || lower.contains("limit reached")
            || lower.contains("too many requests")
            || (lower.contains("quota") && (lower.contains("exceed") || lower.contains("exhaust") || lower.contains("limit") || lower.contains("zero")))
        guard isLimit else { return }

        let kind: ProviderLimit = (lower.contains("usage limit") || lower.contains("insufficient_quota") || lower.contains("billing") || lower.contains("account"))
            ? .account
            : .model
        let delay = UsageQuotaStore.parseRetryDelaySeconds(from: text) ?? (kind == .account ? 900 : 300)
        let until = Date().addingTimeInterval(delay)
        cliDetectedLimit = (kind, until, text)

        if let accID = activeCLITurnAccountID ?? selectedAccount?.id ?? localDataRef?.activeAccount?.id {
            if kind == .account {
                let mods = localDataRef?.aiAccounts.first(where: { $0.id == accID })?.models ?? []
                quotaStore.markAccountLimited(accountID: accID, models: mods, until: until, reason: "Limite da conta atingido")
            } else {
                quotaStore.markModelLimited(accountID: accID, modelID: activeCLITurnModel, until: until, reason: "Limite do modelo atingido")
            }
        }
    }

    static func resolveAgyModelAndEffort(
        requestedModel: String?,
        accountModels: [String],
        selectedEffort: String,
        level: ReasoningEffortLevel
    ) -> (model: String?, effortArg: String?) {
        guard let raw = requestedModel?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty, raw != "auto" else {
            return (requestedModel, selectedEffort == "default" ? nil : level.cliEffortValue)
        }

        let tierSuffixes = ["-xhigh", "-high", "-medium", "-low"]
        if let matchedSuffix = tierSuffixes.first(where: { raw.hasSuffix($0) }) {
            let base = String(raw.dropLast(matchedSuffix.count))
            if selectedEffort != "default" {
                let desiredSuffixes: [String] = {
                    switch level {
                    case .leve: return ["-low", "-medium", "-high"]
                    case .medio: return ["-medium", "-high", "-low"]
                    case .alto: return ["-high", "-xhigh", "-medium"]
                    case .extraAlto, .ultra: return ["-xhigh", "-high", "-medium"]
                    }
                }()
                for suffix in desiredSuffixes {
                    let candidate = base + suffix
                    if accountModels.contains(candidate) {
                        return (candidate, nil)
                    }
                }
            }
            // Modelos com sufixo de nível (-high, -medium, -low, -xhigh) não aceitam --effort na CLI agy.
            return (raw, nil)
        }

        // Modelos explícitos da CLI agy (ex: claude-opus-4-6-thinking, claude-sonnet-4-6) não suportam --effort junto com --model.
        return (raw, nil)
    }

    private func executeHostedChatTurn(threadID: String, task: String, account: AIAccount, model: String,
                                   skipAddingUserMessage: Bool, continuation: [ProviderTextChatClient.ChatMessage]? = nil,
                                   continuationKey: String? = nil) {
        guard activeHostedChatRequest == nil else { return }
        let provider = account.provider
        let requestKind = provider == .nvidia ? "nvidiaRequest" : "apinexRequest"
        let status = "Aguardando \(provider.displayName)…"
        let initialStatus = provider == .nvidia && continuationKey == nil
            ? "Lendo a chave NVIDIA no macOS…" : status
        guard attachments.isEmpty else {
            error = "O chat \(provider.displayName) aceita mensagens de texto. Remova os anexos para enviar."
            return
        }
        let prior = Self.priorMessagesForContinuation(messages, task: task, requestAlreadyInHistory: skipAddingUserMessage)
        let history = prior.suffix(24).map {
            ProviderTextChatClient.ChatMessage(role: $0.author == "Você" ? "user" : "assistant",
                                     content: String($0.text.prefix(6000)))
        }
        let chat = continuation ?? (history + [ProviderTextChatClient.ChatMessage(role: "user", content: task)])
        selected = threadID
        resumed = threadID
        ensureConversationRegistered(id: threadID, title: task, cwd: project?.path ?? "")
        if !skipAddingUserMessage {
            messages.append(Message(author: "Você", text: task, subKind: requestKind))
        } else if let last = messages.lastIndex(where: { $0.author == "Você" }) {
            messages[last].subKind = requestKind
        }
        if continuation == nil { prompt = "" }
        persistCurrentMessages()

        let shouldPersist = !temporaryChat
        let requestID = UUID()
        let turn = requestID.uuidString
        let maxTokens = provider == .apinex && ProviderTextChatClient.outputLimits.contains(apinexMaxTokens) ? apinexMaxTokens : 4096
        let routeDetail = "\(provider.displayName) · \(model) · até \(maxTokens) tokens de saída"
        turnID = turn
        busy = true
        error = nil
        taskStartedAt = Date()
        activeTasks[threadID] = ActiveThreadTask(threadId: threadID, turnId: turn, prompt: task,
                                                 status: "executando", accountId: account.id, accountName: account.name,
                                                 modelName: model, startedAt: Date(), progressNote: initialStatus, steps: [])
        recordActivity(threadId: threadID, note: initialStatus, detail: model, kind: .thinking)
        let request = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            let message: Message
            do {
                let key: String
                if let continuationKey {
                    key = continuationKey
                } else {
                    key = try await Task.detached {
                        try provider == .nvidia ? AccountKeychain.nvidiaAPIKey(accountID: account.id) : AccountKeychain.read(accountID: account.id)
                    }.value
                }
                try Task.checkCancellation()
                if provider == .nvidia {
                    self.activeHostedChatRequest?.nvidiaKey = key
                    self.recordActivity(threadId: threadID, note: status, detail: model, kind: .thinking)
                }
                let progress: (@MainActor (String, String?) -> Void)?
                if provider == .nvidia {
                    progress = { [weak self] text, reported in
                        guard let self, !Task.isCancelled, self.activeHostedChatRequest?.requestID == requestID else { return }
                        self.setNVIDIAConnectionVerified(true, accountID: account.id)
                        self.activeHostedChatRequest?.text = text
                        self.activeHostedChatRequest?.reportedModel = reported
                        self.storeHostedMessage(
                            Message(id: requestID, author: "WisdAI", text: text,
                                    detail: Self.hostedRouteDetail(routeDetail, reportedModel: reported), turnId: turn),
                            threadID: threadID, shouldPersist: shouldPersist, final: false
                        )
                    }
                } else {
                    progress = nil
                }
                let result: ProviderTextChatClient.Completion
                if provider == .nvidia, let progress, continuation != nil || model == ProviderTextChatClient.mistralLarge4 {
                    result = try await Self.completeNVIDIAInBlocks(model: model, chat: chat, key: key,
                                                                   maxTokens: maxTokens, onProgress: progress)
                } else {
                    result = try await ProviderTextChatClient.complete(provider: provider, model: model, messages: chat,
                                                                       key: key, maxTokens: maxTokens, onProgress: progress)
                }
                if provider == .nvidia { self.setNVIDIAConnectionVerified(true, accountID: account.id) }
                message = Message(id: requestID, author: "WisdAI", text: result.text,
                                  detail: Self.hostedRouteDetail(routeDetail, reportedModel: result.reportedModel), turnId: turn)
            } catch {
                guard !Task.isCancelled else { return }
                if case NVIDIAConnectionCheck.Failure.http(401) = error {
                    self.setNVIDIAConnectionVerified(false, accountID: account.id)
                }
                message = Message(author: "Sistema", text: error.localizedDescription, detail: routeDetail, turnId: turn)
            }
            guard !Task.isCancelled, self.activeHostedChatRequest?.requestID == requestID else { return }
            self.activeHostedChatRequest = nil
            self.activeTasks.removeValue(forKey: threadID)
            self.storeHostedMessage(message, threadID: threadID, shouldPersist: shouldPersist, final: true)
            if self.selected == threadID {
                self.turnID = nil
                self.busy = false
                self.resetActivityState()
            }
        }
        activeHostedChatRequest = HostedChatRun(threadID: threadID, requestID: requestID, accountID: account.id,
                                               provider: provider, chat: chat, task: request, shouldPersist: shouldPersist)
    }

    private static func completeNVIDIAInBlocks(model: String, chat: [ProviderTextChatClient.ChatMessage], key: String,
                                               maxTokens: Int, onProgress: @MainActor (String, String?) -> Void) async throws -> ProviderTextChatClient.Completion {
        var retained = ""
        var reportedModel: String?
        var remaining = maxTokens
        let continuationMarker = "[WISDAI_CONTINUA]"
        var shortBlocks = false
        let miniMax = model == ProviderTextChatClient.miniMaxFlash
        while remaining > 0 {
            try Task.checkCancellation()
            var blockLimit = min(miniMax ? 1536 : 640, remaining)
            var input = retained.isEmpty ? chat : hostedContinuation(chat, checkpoint: retained)
            if shortBlocks {
                input.append(.init(role: "user", content: """
                Entregue agora um trecho curto da resposta solicitada, com até oito linhas completas ou dois parágrafos curtos.
                Se ainda restar trabalho, termine o trecho com \(continuationMarker) em uma linha separada. Se concluir, encerre normalmente.
                """))
            }
            let block: ProviderTextChatClient.Completion
            do {
                block = try await ProviderTextChatClient.complete(provider: .nvidia, model: model, messages: input,
                                                                  key: key, maxTokens: blockLimit, timeout: shortBlocks ? 60 : 45)
            } catch let error as URLError where error.code == .timedOut
                && model == ProviderTextChatClient.mistralLarge4 && !shortBlocks {
                shortBlocks = true
                continue
            } catch NVIDIAConnectionCheck.Failure.tokenBudgetBeforeText where remaining > blockLimit {
                remaining -= blockLimit
                blockLimit = min(miniMax ? 2560 : 1280, remaining)
                try Task.checkCancellation()
                block = try await ProviderTextChatClient.complete(provider: .nvidia, model: model, messages: input,
                                                                  key: key, maxTokens: blockLimit, timeout: 75)
            }
            try Task.checkCancellation()
            reportedModel = block.reportedModel ?? reportedModel
            let trimmed = block.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let marker = "\n" + continuationMarker
            let requestsContinuation = shortBlocks && trimmed.hasSuffix(marker)
            let visible = requestsContinuation ? String(trimmed.dropLast(marker.count)) : block.text
            let combined = retained.isEmpty ? visible : retained + "\n" + visible
            if !requestsContinuation && block.finishReason != "length" {
                return .init(text: combined, reportedModel: reportedModel, finishReason: block.finishReason)
            }
            let checkpoint = requestsContinuation ? combined : hostedCheckpoint(combined)
            guard !checkpoint.isEmpty, checkpoint != retained else {
                if retained.isEmpty { return block }
                return .init(text: retained, reportedModel: reportedModel, finishReason: block.finishReason)
            }
            retained = checkpoint
            remaining -= min(blockLimit, max(1, block.outputTokens ?? blockLimit))
            onProgress(retained + "\n", reportedModel)
        }
        return .init(text: retained, reportedModel: reportedModel, finishReason: "length")
    }

    private static func hostedRouteDetail(_ detail: String, reportedModel: String?) -> String {
        reportedModel.map { "\(detail) · Modelo informado pela API: \($0)" } ?? detail
    }

    private func storeHostedMessage(_ message: Message, threadID: String, shouldPersist: Bool, final: Bool) {
        if selected == threadID {
            if let index = messages.firstIndex(where: { $0.id == message.id }) { messages[index] = message }
            else { messages.append(message) }
            if final { persistCurrentMessages() }
            else { schedulePersistMessages() }
        } else if shouldPersist && final {
            var stored = ChatStorage.shared.loadMessages(for: threadID)
            if let index = stored.firstIndex(where: { $0.id == message.id }) { stored[index] = message }
            else { stored.append(message) }
            ChatStorage.shared.saveMessages(stored, for: threadID)
        }
    }

    static func hostedCheckpoint(_ text: String) -> String {
        let complete: Substring
        if let newline = text.lastIndex(where: \.isNewline),
           !text[..<newline].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            complete = text[..<newline]
        } else if let end = text.range(of: #"[.!?](?=\s|$)"#, options: [.regularExpression, .backwards]) {
            complete = text[..<end.upperBound]
        } else {
            return ""
        }
        return complete.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func hostedContinuation(_ chat: [ProviderTextChatClient.ChatMessage], checkpoint: String) -> [ProviderTextChatClient.ChatMessage] {
        let lastLine = checkpoint.split(whereSeparator: \.isNewline).last?.trimmingCharacters(in: .whitespaces)
        let number = lastLine.flatMap { line -> (value: Int, digits: Int)? in
            guard line.range(of: #"^[0-9]{1,6}[.)]\s"#, options: .regularExpression) != nil else { return nil }
            let digits = line.prefix(while: { $0.isASCII && $0.isNumber })
            guard let value = Int(digits) else { return nil }
            return (value, digits.count)
        }
        let nextItem = number.map { "\nO último item completo foi \($0.value). Comece pelo item \(String(format: "%0*d", $0.digits, $0.value + 1))." } ?? ""
        return chat + [
            .init(role: "assistant", content: checkpoint),
            .init(role: "user", content: """
            Continue a mesma resposta a partir da primeira parte ainda incompleta. A resposta anterior acima é o trecho já concluído.
            Mantenha os dados, o formato e as instruções originais. Escreva somente a continuação. Em listas numeradas, comece pelo número seguinte.\(nextItem)
            """)
        ]
    }

    private func nvidiaHandoffModels(for account: AIAccount) -> [String] {
        guard busy, !handoffPending, !accountBusy, !recovery.isRecovering, !temporaryChat,
              attachments.isEmpty, pendingApprovals.isEmpty,
              let run = activeHostedChatRequest, run.provider == .nvidia,
              run.threadID == selected, run.accountID == account.id, selectedAccount?.id == account.id, run.nvidiaKey != nil,
              let sourceModel = activeTasks[run.threadID]?.modelName,
              !Self.hostedCheckpoint(run.text).isEmpty else { return [] }
        return account.models.filter {
            $0 != sourceModel && $0 != "auto"
                && quotaStore.availability(accountID: account.id, modelID: $0, account: account) != .exhausted
        }
    }

    private func switchActiveNVIDIAModel(to destination: AIAccount, model: String) {
        guard nvidiaHandoffModels(for: destination).contains(model), let run = activeHostedChatRequest,
              let key = run.nvidiaKey, let source = activeTasks[run.threadID] else { return }
        let checkpoint = Self.hostedCheckpoint(run.text)
        let token = UUID()
        hostedHandoffToken = token
        run.task.cancel()
        let title = AIProvider.modelDisplayName(for: model)
        recordActivity(threadId: run.threadID, note: "Retomando com \(title)…", kind: .thinking)
        Task { @MainActor [weak self] in
            await run.task.value
            guard let self, self.hostedHandoffToken == token else { return }
            self.hostedHandoffToken = nil
            self.activeHostedChatRequest = nil
            self.activeTasks.removeValue(forKey: run.threadID)
            let detail = Self.hostedRouteDetail("NVIDIA NIM · \(source.modelName) · resposta interrompida",
                                               reportedModel: run.reportedModel)
            self.storeHostedMessage(Message(id: run.requestID, author: "WisdAI", text: checkpoint,
                                            detail: detail, turnId: run.requestID.uuidString),
                                    threadID: run.threadID, shouldPersist: run.shouldPersist, final: true)
            guard self.selected == run.threadID, self.selectedAccount?.id == run.accountID,
                  self.pendingApprovals.isEmpty else {
                if self.selected == run.threadID {
                    self.turnID = nil
                    self.busy = false
                    self.resetActivityState()
                }
                return
            }
            self.chooseCatalogModel(model, accountID: destination.id)
            self.messages.append(Message(author: "Sistema", text: "Tarefa retomada com \(title) na mesma conta NVIDIA."))
            self.persistCurrentMessages()
            self.executeHostedChatTurn(threadID: run.threadID, task: source.prompt, account: destination,
                                       model: model, skipAddingUserMessage: true,
                                       continuation: Self.hostedContinuation(run.chat, checkpoint: checkpoint), continuationKey: key)
        }
    }

    func executeCLITurn(
        id: String,
        task: String,
        instruction: String,
        model: String?,
        projectURL: URL?,
        cliPath: String,
        skipAddingUserMessage: Bool = false,
        accountID: UUID? = nil,
        retryDepth: Int = 0,
        forceReadOnly: Bool = false,
        providerContinuation: String? = nil,
        permissionsOverride: Int? = nil,
        projectWriteScopeOverride: ProjectWriteScope? = nil,
        freshProviderSession: Bool = false,
        automaticInSandbox: Bool = false
    ) {
        unseenCompletedThreads.remove(id)
        ensureConversationRegistered(id: id, title: task, cwd: projectURL?.path ?? "")
        let priorMessages = Self.priorMessagesForContinuation(messages, task: task, requestAlreadyInHistory: skipAddingUserMessage)
        let names = attachments.map(\.name).joined(separator: ", ")
        if !skipAddingUserMessage {
            messages.append(Message(author: "Você", text: [task, names].filter { !$0.isEmpty }.joined(separator: "\n"), subKind: "cliRequest"))
            persistCurrentMessages()
        } else if let index = messages.lastIndex(where: { $0.author == "Você" }),
                  messages[index].text == task || messages[index].text.hasPrefix(task + "\n") {
            messages[index].subKind = "cliRequest"
            persistCurrentMessages()
        }
        let attachedPaths: [String] = providerContinuation != nil ? [] : attachments.compactMap { att in
            (att.input["path"] as? String) ?? (att.input["url"] as? String) ?? att.name
        }
        if providerContinuation == nil {
            attachments = []
            prompt = ""
        }
        busy = true
        error = nil
        taskStartedAt = Date()
        let turnId = UUID().uuidString
        self.turnID = turnId
        let isAgy = cliPath.hasSuffix("agy") || cliPath.contains("/agy")
        let targetAccountID = accountID ?? selectedAccount?.id ?? localDataRef?.activeAccount?.id
        let accountCatalog = localDataRef?.aiAccounts.first(where: { $0.id == targetAccountID })?.models ?? selectedAccount?.models ?? []
        let resolvedAgy = isAgy && providerContinuation == nil
            ? Self.resolveAgyModelAndEffort(requestedModel: model, accountModels: accountCatalog, selectedEffort: selectedEffort, level: reasoningLevel)
            : (model: model, effortArg: nil)
        let effectiveModel = resolvedAgy.model ?? model

        self.activeCLITurnModel = effectiveModel ?? selectedAccount?.currentModel ?? "auto"
        self.activeCLITurnAccountID = targetAccountID
        self.cliStepTokenCounts = [:]
        self.cliDetectedLimit = nil
        self.cliExecutionError = nil
        self.antigravityFinishReason = nil
        self.cliContinuationTurnID = providerContinuation == nil ? nil : turnId
        self.claudeResultSucceeded = false
        self.claudeMessageID = ""

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: cliPath)
        var args: [String] = []
        if let dirPath = projectURL?.path, !dirPath.isEmpty {
            let check = ProjectContextResolver.validateDirectorySync(path: dirPath)
            if !(check.exists && check.accessible) {
                let errText = check.error ?? "Diretório associado '\(dirPath)' inacessível."
                self.error = errText
                self.busy = false
                self.messages.append(Message(author: "Sistema", text: "⚠️ \(errText)"))
                self.persistCurrentMessages()
                self.publishExecutionEvent(
                    threadId: id,
                    turnId: turnId,
                    kind: .taskBlocked,
                    title: "Diretório inacessível",
                    detail: errText,
                    filePath: dirPath,
                    succeeded: false
                )
                return
            }
        }
        let isClaudeCLI = cliPath.hasSuffix("claude") || cliPath.contains("/claude")
        let effectiveMode = forceReadOnly ? 0 : min(permissionsOverride ?? mode, mode)
        let cwd = projectURL?.path ?? FileManager.default.homeDirectoryForCurrentUser.path
        let writeScope = isAgy && effectiveMode == 1
            ? (providerContinuation == nil ? currentProjectWriteScope(cwd) : projectWriteScopeOverride)
            : nil
        let automaticApproval = automaticInSandbox && writeScope != nil
        if isAgy, effectiveMode == 1, writeScope == nil,
           !resolvedProjectContext.additionalPaths.isEmpty {
            error = "Não foi possível confirmar todas as pastas vinculadas antes de iniciar o Gemini."
            busy = false
            turnID = nil
            return
        }
        if effectiveMode == 0 {
            if isAgy {
                args.append(contentsOf: ["--mode", "plan", "--sandbox"])
            } else if isClaudeCLI {
                args.append(contentsOf: ["--restricted", "--no-chrome", "--strict-mcp-config",
                                         "--permission-mode", "plan", "--tools", "Read,Glob,Grep"])
            }
        } else if effectiveMode == 1 {
            if isAgy {
                args.append(contentsOf: Self.antigravityProjectWriteArguments(automaticInSandbox: automaticApproval))
            } else if isClaudeCLI {
                args.append(contentsOf: ["--permission-mode", "acceptEdits"])
            }
        } else {
            if isAgy {
                args.append(contentsOf: ["--mode", "auto", "--dangerously-skip-permissions"])
            } else {
                args.append("--dangerously-skip-permissions")
            }
        }
        var effectiveInstruction = instruction
        if !attachedPaths.isEmpty {
            effectiveInstruction += "\n\n[Arquivos anexados: \(attachedPaths.joined(separator: ", "))]"
        }
        activeCLITurnContext = isAgy || isClaudeCLI ? CLITurnContext(
            id: turnId, cwd: writeScope?.cwd ?? cwd,
            instruction: providerContinuation ?? effectiveInstruction, mode: effectiveMode, projectWriteScope: writeScope,
            automaticSandboxApproval: automaticApproval
        ) : nil
        let existingAgyId = isAgy ? self.conversations.first(where: { $0.id == id })?.agyConversationId : nil

        if isAgy {
            args.append(contentsOf: ["--output-format", "stream-json"])
            if effectiveMode == 1 {
                args.append(contentsOf: writeScope?.antigravityArguments ?? [])
            } else {
                for extraDir in resolvedProjectContext.additionalPaths where !extraDir.isEmpty && FileManager.default.fileExists(atPath: extraDir) {
                    args.append(contentsOf: ["--add-dir", extraDir])
                }
            }
            if let effortArg = resolvedAgy.effortArg {
                args.append(contentsOf: ["--effort", effortArg])
            }
            if let existingAgyId, !existingAgyId.isEmpty, !freshProviderSession {
                args.append(contentsOf: ["--conversation", existingAgyId])
            }
        } else if isClaudeCLI {
            proc.environment = AgentCLIAuthenticator.claudeEnvironment()
            args.append(contentsOf: ["--setting-sources", "", "--output-format", "stream-json",
                                     "--verbose", "--include-partial-messages"])
            if reasoningLevel != .medio {
                effectiveInstruction = "[Esforço de raciocínio: \(reasoningLevel.title) (\(reasoningLevel.effortValue))]\n" + effectiveInstruction
            }
        } else if reasoningLevel != .medio {
            effectiveInstruction = "[Esforço de raciocínio: \(reasoningLevel.title) (\(reasoningLevel.effortValue))]\n" + effectiveInstruction
        }

        if providerContinuation == nil {
            effectiveInstruction = Self.buildPriorConversationContextPrompt(
                priorMessages: priorMessages, currentTask: effectiveInstruction, isEdit: false
            )
        }
        args.append(contentsOf: ["-p", effectiveInstruction])
        if let finalModel = effectiveModel, !finalModel.isEmpty && finalModel != "auto" {
            args.append(contentsOf: ["--model", finalModel])
        }
        proc.arguments = args
        proc.currentDirectoryURL = URL(fileURLWithPath: writeScope?.cwd ?? cwd, isDirectory: true)
        proc.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        activeCLIProcess = proc

        let modelDisplay = AIProvider.modelDisplayName(for: effectiveModel ?? "auto")
        let initialStep = TaskActivityStep(title: "Analisando solicitação", detail: "Modelo: \(modelDisplay)", isCompleted: false, kind: .thinking)
        let runningTask = ActiveThreadTask(
            threadId: id,
            turnId: turnId,
            prompt: task,
            status: "executando",
            accountId: activeCLITurnAccountID,
            accountName: selectedAccount?.name ?? "CLI",
            modelName: effectiveModel ?? "auto",
            startedAt: Date(),
            progressNote: "Pensando…",
            steps: [initialStep]
        )
        activeTasks[id] = runningTask
        if id == selected {
            currentActivityNote = "Pensando…"
            currentActivityDetail = "Modelo: \(modelDisplay)"
            currentActivityKind = .thinking
            currentActivitySteps = [initialStep]
        }
        publishExecutionEvent(
            threadId: id,
            turnId: turnId,
            kind: .taskStarted,
            title: "Executando com \(modelDisplay)",
            detail: projectURL?.path
        )

        Task.detached { [weak self] in
            do {
                try proc.run()
                let reader = pipe.fileHandleForReading
                var buffer = Data()
                while true {
                    let data = reader.availableData
                    if data.isEmpty { break }
                    buffer.append(data)
                    while let newline = buffer.range(of: Data([0x0A])) {
                        let lineData = buffer.subdata(in: 0..<newline.lowerBound)
                        buffer.removeSubrange(0..<newline.upperBound)
                        if let line = String(data: lineData, encoding: .utf8) {
                            await MainActor.run { [weak self] in
                                self?.handleCLILine(line, threadId: id, turnId: turnId)
                            }
                        }
                    }
                }
                if !buffer.isEmpty, let line = String(data: buffer, encoding: .utf8) {
                    await MainActor.run { [weak self] in
                        self?.handleCLILine(line, threadId: id, turnId: turnId)
                    }
                }
                proc.waitUntilExit()
                let exitStatus = proc.terminationStatus
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    guard self.turnID == turnId || self.activeTasks[id]?.turnId == turnId else { return }
                    self.flushCLIText()
                    if self.activeCLIProcess === proc { self.activeCLIProcess = nil }
                    self.activeCLITurnContext = nil
                    self.activeTasks.removeValue(forKey: id)
                    self.resetActivityState()
                    if let handoff = self.providerHandoff, handoff.source.turnId == turnId {
                        let interrupted = isAgy ? self.antigravityFinishReason == "interrupted"
                            : Self.claudeWasInterrupted(exitStatus: exitStatus, signal: proc.terminationReason == .uncaughtSignal,
                                                        completed: self.claudeResultSucceeded)
                        if interrupted {
                            self.turnID = nil
                            self.cliExecutionError = nil
                            self.cliDetectedLimit = nil
                            self.resumeProviderHandoff(handoff)
                            return
                        }
                        self.providerHandoff = nil
                        if exitStatus != 0 {
                            self.error = "O motor de origem fechou sem confirmar a interrupção. O histórico foi preservado."
                        }
                    }

                    if let detected = self.cliDetectedLimit, (exitStatus != 0 || self.automaticFallback) {
                        self.cliDetectedLimit = nil
                        self.cliExecutionError = nil
                        if providerContinuation == nil && self.automaticFallback && self.autoFallbackToNextAccount(
                            forTask: task,
                            onThread: id,
                            failedModel: effectiveModel,
                            limitKind: detected.kind,
                            until: detected.until,
                            reason: detected.message,
                            skipAddingUserMessage: true,
                            retryDepth: retryDepth + 1
                        ) {
                            return
                        }
                        self.error = "Limite atingido (\(modelDisplay)). Próxima liberação prevista: \(detected.until.formatted(date: .omitted, time: .shortened))."
                    } else if exitStatus != 0 || self.cliExecutionError != nil {
                        let rawErr = self.cliExecutionError ?? "O motor CLI encerrou com código \(exitStatus)."
                        self.cliExecutionError = nil
                        let hasAssistantReply = self.messages.contains(where: {
                            $0.turnId == turnId && $0.kind == .text && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        })
                        if !hasAssistantReply {
                            self.error = rawErr
                            self.messages.append(Message(author: "Sistema", text: "⚠️ \(rawErr)"))
                        }
                    }

                    if self.selected != id {
                        self.unseenCompletedThreads.insert(id)
                    }
                    let finalReplyText = self.messages.last(where: {
                        $0.turnId == turnId && ($0.author == "WisdAI" || $0.author == "WisdCode") && $0.kind == .text
                    })?.text
                    if let activeErr = self.error, !activeErr.isEmpty {
                        self.publishExecutionEvent(
                            threadId: id,
                            turnId: turnId,
                            kind: .taskFailed,
                            title: "Falha na execução",
                            detail: activeErr,
                            succeeded: false
                        )
                    } else {
                        self.publishExecutionEvent(
                            threadId: id,
                            turnId: turnId,
                            kind: .taskCompleted,
                            title: "Execução concluída",
                            detail: finalReplyText,
                            succeeded: true
                        )
                    }
                    if self.selected == id {
                        self.busy = false
                    }
                    if !self.conversations.contains(where: { $0.id == id }) {
                        let title = String(task.prefix(32))
                        let conv = Conversation(id: id, title: title.isEmpty ? "Nova Conversa" : title,
                                                cwd: projectURL?.path ?? "")
                        self.conversations.insert(conv, at: 0)
                    }
                    self.persistCurrentMessages()
                    self.drainQueuedFollowUpIfAny(for: id)
                }
            } catch {
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    guard self.turnID == turnId || self.activeTasks[id]?.turnId == turnId else { return }
                    if self.activeCLIProcess === proc { self.activeCLIProcess = nil }
                    self.activeCLITurnContext = nil
                    if self.providerHandoff?.source.turnId == turnId { self.providerHandoff = nil }
                    self.activeTasks.removeValue(forKey: id)
                    self.resetActivityState()
                    self.error = "Falha ao executar o agente CLI: \(error.localizedDescription)"
                    self.publishExecutionEvent(
                        threadId: id,
                        turnId: turnId,
                        kind: .taskFailed,
                        title: "Falha ao executar CLI",
                        detail: error.localizedDescription,
                        succeeded: false
                    )
                    if self.selected == id { self.busy = false }
                }
            }
        }
    }

    private func startTurn(_ id: String, _ task: String, instructionOverride: String? = nil, modelOverride: String? = nil, cwdOverride: String? = nil, skipAddingUserMessage: Bool = false, forceReadOnly: Bool = false, continuation: TurnContinuation? = nil, automaticInSandbox: Bool = false) {
        unseenCompletedThreads.remove(id)
        ensureConversationRegistered(id: id, title: task, cwd: cwdOverride ?? project?.path ?? "")
        let names = attachments.map(\.name).joined(separator: ", ")
        var inputs = continuation == nil ? attachments.map(\.input) : []
        let resolvedPrompt = (instructionOverride?.isEmpty == false) ? instructionOverride! : task
        let instruction = resolvedPrompt.isEmpty ? "Responda ao conteúdo anexado." : resolvedPrompt
        inputs.insert(["type": "text", "text": instruction, "textElements": []], at: 0)
        let modelToUse = modelOverride ?? (selectedModel != "auto" ? selectedModel : models.first(where: \.isDefault)?.id ?? models.first?.id)
        let effectiveMode = forceReadOnly ? 0 : min(continuation?.mode ?? mode, mode)
        let cwd = cwdOverride ?? project?.path ?? ""
        let writeScope = effectiveMode == 1
            ? (continuation == nil ? currentProjectWriteScope(cwd) : continuation?.projectWriteScope)
            : nil
        let automaticApproval = (continuation?.automaticSandboxApproval ?? automaticInSandbox) && writeScope != nil
        if effectiveMode == 1, writeScope == nil, continuation == nil,
           !resolvedProjectContext.additionalPaths.isEmpty {
            error = "Não foi possível confirmar todas as pastas vinculadas antes de iniciar o Codex."
            busy = false
            return
        }
        let effort = continuation.map { record in
            let original = record.effort == "ultra" ? "xhigh" : record.effort
            return models.first(where: { $0.id == modelToUse })?.efforts.contains(original) == true ? original : "default"
        } ?? selectedEffort
        do {
            let chosen = modelToUse ?? "auto"
            try recovery.begin(threadID: id, task: task, inputs: inputs, mode: effectiveMode, effort: effort,
                               cwd: writeScope?.cwd ?? cwd, ephemeral: temporaryChat, model: chosen,
                               baselineTurnID: knownLastTurns[id], baselineKnown: loadedHistories.contains(id),
                               providerHandoffInstruction: continuation?.originalInstruction, projectWriteScope: writeScope,
                               automaticSandboxApproval: automaticApproval)
        } catch { self.error = error.localizedDescription; busy = false; return }
        if !skipAddingUserMessage {
            messages.append(Message(author: "Você", text: [task, names].filter { !$0.isEmpty }.joined(separator: "\n")))
            persistCurrentMessages()
        }
        if continuation == nil {
            sentAttachments = attachments
            attachments = []
            prompt = ""
        }
        var turnParameters: JSON = [
            "threadId": id,
            "input": inputs,
            "sandboxPolicy": ProjectWriteScope.codexSandbox(mode: effectiveMode, scope: writeScope),
            "approvalPolicy": ProjectWriteScope.codexApprovalPolicy(mode: effectiveMode, automaticInSandbox: automaticApproval, scope: writeScope),
        ]
        if let writeScope { turnParameters["cwd"] = writeScope.cwd }
        if let modelToUse, modelToUse != "auto" { turnParameters["model"] = modelToUse }
        if effort != "default" {
            turnParameters["effort"] = effort == "ultra" ? "xhigh" : effort
        }
        if continuation != nil { explicitModelTurns.insert(id) }

        let initialStep = TaskActivityStep(title: "Analisando solicitação", detail: "Modelo: \(modelToUse ?? selectedModel)", isCompleted: false, kind: .thinking)
        let runningTask = ActiveThreadTask(
            threadId: id,
            prompt: task,
            status: "executando",
            accountId: selectedAccount?.id,
            accountName: selectedAccount?.name ?? "Padrão",
            modelName: modelToUse ?? selectedModel,
            startedAt: Date(),
            progressNote: "Pensando…",
            steps: [initialStep]
        )
        activeTasks[id] = runningTask
        if id == selected {
            taskStartedAt = Date()
            currentActivityNote = "Pensando…"
            currentActivityDetail = nil
            currentActivityKind = .thinking
            currentActivitySteps = [initialStep]
            persistCurrentMessages()
        }

        request("turn/start", turnParameters) { [weak self] response in
            guard let self else { return }
            if let turn = self.accept(response)?["turn"] as? JSON {
                let tid = turn["id"] as? String
                if self.selected == id { self.turnID = tid }
                self.activeTasks[id]?.turnId = tid
                if let tid {
                    self.recovery.accepted(id, turnID: tid)
                    if continuation != nil, self.selected == id {
                        self.messages.append(Message(author: "Sistema", text: "Tarefa retomada com \(AIProvider.modelDisplayName(for: modelToUse ?? self.selectedModel)) neste chat."))
                        self.persistCurrentMessages()
                    }
                    if continuation == nil, self.selected == id,
                       let userIdx = self.messages.lastIndex(where: { $0.author == "Você" && $0.turnId == nil }) {
                        self.messages[userIdx].turnId = tid
                        self.persistCurrentMessages()
                    }
                }
            } else {
                let failure = response["error"] as? JSON
                let failureMsg = failure?["message"] as? String ?? ""
                if continuation != nil {
                    self.explicitModelTurns.remove(id)
                    self.recovery.finished(id)
                    self.activeTasks.removeValue(forKey: id)
                    if self.selected == id {
                        self.busy = false
                        self.resetActivityState()
                        self.error = failureMsg.isEmpty ? "O modelo selecionado não confirmou a retomada." : failureMsg
                    }
                    return
                }
                let lowerFailure = failureMsg.lowercased()
                let classified = ProviderLimit.classify(failure ?? [:])
                let isUnsupportedModel = lowerFailure.contains("is not supported")
                    || lowerFailure.contains("model_not_found")
                    || lowerFailure.contains("unsupported model")
                let isLimit = classified != nil || lowerFailure.contains("usage limit") || lowerFailure.contains("quota") || isUnsupportedModel
                if isLimit {
                    let kind = isUnsupportedModel ? .model : (classified ?? .account)
                    let delay = UsageQuotaStore.parseRetryDelaySeconds(from: failureMsg) ?? (kind == .account ? 900 : 300)
                    if self.autoFallbackToNextAccount(
                        forTask: task,
                        onThread: id,
                        failedModel: modelToUse,
                        limitKind: kind,
                        until: Date().addingTimeInterval(delay),
                        reason: failureMsg,
                        skipAddingUserMessage: true
                    ) {
                        return
                    }
                }
                if let failure, self.recovery.failed(threadID: id, turnID: nil, failure: failure) { self.error = nil; return }
                self.recovery.finished(id)
                self.activeTasks.removeValue(forKey: id)
                self.attachments = self.sentAttachments
                self.sentAttachments = []
                self.prompt = task
                if self.selected == id { self.busy = false }
            }
        }
    }

    private var activeModelHandoffCheckpoint: RecoveryCheckpoint? {
        guard ready, busy, let id = selected, let task = activeTasks[id],
              !isBackgroundThread(id), activeCLIProcess == nil, pendingApprovals.isEmpty,
              selectedAccount?.provider == .openai, task.accountId == selectedAccount?.id,
              let record = recovery.journal.records[id], let original = record.target,
              let active = accountChoices.first(where: \.active),
              original.session == active.id, original.workspace == active.workspaceID,
              let accepted = record.acceptedTurnID, accepted == task.turnId,
              record.projectWriteScope == nil || matchesCurrentWriteScope(record.projectWriteScope) else { return nil }
        return record
    }

    func canSelectModel(_ model: String, availability: QuotaAvailability) -> Bool {
        guard !handoffPending, !accountBusy, !recovery.isRecovering else { return false }
        if !busy { return true }
        return availability != .exhausted && model != activeTasks[selected ?? ""]?.modelName
            && models.contains { $0.id == model } && activeModelHandoffCheckpoint != nil
    }

    func switchActiveModel(to modelID: String, availability: QuotaAvailability) {
        guard canSelectModel(modelID, availability: availability),
              let checkpoint = activeModelHandoffCheckpoint, let source = checkpoint.acceptedTurnID,
              let model = models.first(where: { $0.id == modelID }) else { return }
        let handoff = ModelHandoff(backend: backendGeneration, checkpoint: checkpoint, sourceTurnID: source, model: model)
        modelHandoff = handoff
        let thread = checkpoint.threadID
        recordActivity(threadId: thread, note: "Trocando para \(model.name)…", detail: nil, kind: .thinking)
        request("turn/interrupt", ["threadId": thread, "turnId": source]) { [weak self] response in
            guard let self, self.modelHandoff?.token == handoff.token, let failure = response["error"] as? JSON else { return }
            self.modelHandoff = nil
            self.error = failure["message"] as? String ?? "O Codex não confirmou a interrupção para troca de modelo."
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
            guard let self, self.modelHandoff?.token == handoff.token else { return }
            self.modelHandoff = nil
            self.error = "O Codex não confirmou o fim do turno anterior. A troca de modelo foi pausada."
        }
    }

    private func resumeModelHandoff(_ handoff: ModelHandoff) {
        let record = handoff.checkpoint
        guard selected == record.threadID, pendingApprovals.isEmpty, backendGeneration == handoff.backend,
              selectedAccount?.provider == .openai, selectedAccount?.profileDirectory == backendProfile,
              record.projectWriteScope == nil || matchesCurrentWriteScope(record.projectWriteScope),
              let target = record.target, let account = accountChoices.first(where: \.active),
              account.id == target.session, account.workspaceID == target.workspace else {
            error = "A conta ou as aprovações mudaram durante a troca. O histórico foi preservado."
            return
        }
        let previous = messages.filter {
            $0.turnId == handoff.sourceTurnID && $0.kind == .text && $0.author == "WisdAI"
        }.map(\.text).joined(separator: "\n\n")
        let visibleProgress = previous.count <= 6000 ? previous
            : String(previous.prefix(2000)) + "\n[… trecho intermediário no histórico do chat …]\n" + String(previous.suffix(4000))
        let instruction = """
        Continue a tarefa original deste mesmo chat após a troca explícita de modelo. Use a entrada original, o histórico desta sessão e os resultados das ferramentas já registradas. Preserve o trabalho concluído e retome do ponto alcançado. Antes de repetir qualquer operação com efeitos, confira se ela já ocorreu. Se estava escrevendo uma resposta em partes, continue a partir da última parte completa.

        Trecho da resposta produzida antes da troca:
        \(visibleProgress.isEmpty ? "(Nenhum trecho de resposta disponível.)" : visibleProgress)
        """
        error = nil
        selectedModel = handoff.model.id
        if var account = selectedAccount, let index = account.models.firstIndex(of: handoff.model.id) {
            account.activeModelIndex = index
            selectedAccount = account
            localDataRef?.addAccount(account)
        }
        activeTurnMetadataByThread.removeValue(forKey: record.threadID)
        persistCurrentMessages()
        busy = true
        startTurn(record.threadID, record.task, instructionOverride: instruction, modelOverride: handoff.model.id,
                  cwdOverride: record.cwd, skipAddingUserMessage: true,
                  continuation: TurnContinuation(mode: record.mode, effort: record.effort,
                                                 originalInstruction: record.providerHandoffInstruction,
                                                 projectWriteScope: record.projectWriteScope,
                                                 automaticSandboxApproval: record.automaticSandboxApproval == true))
    }

    static func antigravityProjectWriteArguments(automaticInSandbox: Bool) -> [String] {
        let toolPermission = automaticInSandbox ? "proceed-in-sandbox" : "request-review"
        return ["--mode", "accept-edits", "--sandbox", "--settings",
                #"{"allowNonWorkspaceAccess":false,"toolPermission":"\#(toolPermission)"}"#]
    }

    static func providerHandoffMode(from source: AIProvider, to destination: AIProvider,
                                    sourceMode: Int, pinnedProject: Bool) -> Int? {
        if source == destination || sourceMode == 0 { return sourceMode }
        let isCodexGemini = (source == .openai && destination == .gemini) ||
            (source == .gemini && destination == .openai)
        return isCodexGemini && sourceMode == 1 && pinnedProject ? 1 : nil
    }

    func projectWriteScope(_ cwd: String, projectID: UUID?) -> ProjectWriteScope? {
        if let projectID {
            guard let item = localDataRef?.projects.first(where: { $0.id == projectID }),
                  item.matchesPath(cwd) else { return nil }
            return ProjectWriteScope(cwd: cwd, additionalPaths: item.allPaths, projectID: projectID)
        }
        return ProjectWriteScope(cwd: cwd, additionalPaths: [])
    }

    func currentProjectWriteScope(_ cwd: String) -> ProjectWriteScope? {
        guard !cwd.isEmpty, let project,
              ProjectWriteScope.canonicalPath(cwd) == ProjectWriteScope.canonicalPath(project.path) else { return nil }
        return projectWriteScope(cwd, projectID: resolvedProjectContext.projectID)
    }

    private func matchesCurrentWriteScope(_ scope: ProjectWriteScope?) -> Bool {
        guard let scope else { return false }
        return currentProjectWriteScope(scope.cwd) == scope
    }

    private func handoffMode(to account: AIAccount) -> Int? {
        guard busy, !handoffPending, !accountBusy,
              !scheduledBusy, !recovery.isRecovering, !temporaryChat, pendingApprovals.isEmpty,
              [.openai, .gemini, .claude].contains(account.provider), isAccountExecutableNow(account),
              let current = selectedAccount, let id = selected, let source = activeTasks[id],
              source.accountId == current.id, let sourceTurn = source.turnId else { return nil }
        let changesCodexRoute = account.provider == .openai &&
            (account.profileDirectory != backendProfile || account.sessionID != accountChoices.first(where: \.active)?.id)
        if changesCodexRoute && activeTasks.keys.contains(where: { $0 != id && !isBackgroundThread($0) }) { return nil }
        let sourceMode: Int
        let writeScope: ProjectWriteScope?
        switch current.provider {
        case .openai:
            guard current.id != account.id, let checkpoint = activeModelHandoffCheckpoint else { return nil }
            sourceMode = checkpoint.mode
            writeScope = checkpoint.projectWriteScope
        case .gemini, .claude:
            guard ready, activeCLIProcess?.isRunning == true,
                  let cli = activeCLITurnContext, cli.id == sourceTurn,
                  account.provider != current.provider || account.id == current.id else { return nil }
            sourceMode = cli.mode
            writeScope = cli.projectWriteScope
        default:
            return nil
        }
        let needsPinnedProject = sourceMode == 1 && current.provider != account.provider
        return Self.providerHandoffMode(from: current.provider, to: account.provider, sourceMode: sourceMode,
                                        pinnedProject: needsPinnedProject && matchesCurrentWriteScope(writeScope))
    }

    func handoffModels(for account: AIAccount) -> [String] {
        if account.provider == .nvidia { return nvidiaHandoffModels(for: account) }
        guard handoffMode(to: account) != nil else { return [] }
        let current = activeTasks[selected ?? ""]
        return account.models.filter { model in
            model != "auto" && (account.id != current?.accountId || model != current?.modelName)
                && UsageQuotaStore.isModelCompatible(model, with: account)
                && quotaStore.availability(accountID: account.id, modelID: model, account: account) != .exhausted
        }
    }

    func switchActiveProvider(to destination: AIAccount, model: String) {
        if destination.provider == .nvidia {
            switchActiveNVIDIAModel(to: destination, model: model)
            return
        }
        guard let transferMode = handoffMode(to: destination), handoffModels(for: destination).contains(model),
              let provider = selectedAccount?.provider, let thread = selected, let source = activeTasks[thread],
              let sourceTurn = source.turnId else { return }
        let handoff: ProviderHandoff
        if provider == .openai {
            guard let checkpoint = activeModelHandoffCheckpoint,
                  let input = try? JSONSerialization.jsonObject(with: checkpoint.originalInput) as? [JSON],
                  input.allSatisfy({ $0["type"] as? String == "text" }) else {
                error = "A transferência desta tarefa requer uma entrada de texto. A tarefa continua no Codex."
                return
            }
            let original = checkpoint.providerHandoffInstruction
                ?? ([source.prompt] + input.dropFirst().compactMap { $0["text"] as? String }).joined(separator: "\n\n")
            handoff = ProviderHandoff(source: source, destination: destination, model: model,
                                      mode: transferMode, sourceProvider: provider, cwd: checkpoint.cwd,
                                      originalInstruction: original, projectWriteScope: checkpoint.projectWriteScope,
                                      automaticSandboxApproval: checkpoint.automaticSandboxApproval == true)
        } else {
            guard let cli = activeCLITurnContext else { return }
            handoff = ProviderHandoff(source: source, destination: destination, model: model,
                                      mode: transferMode, sourceProvider: provider, cwd: cli.cwd,
                                      originalInstruction: cli.instruction, projectWriteScope: cli.projectWriteScope,
                                      automaticSandboxApproval: cli.automaticSandboxApproval)
        }
        providerHandoff = handoff
        recordActivity(threadId: thread, note: "Trocando para \(destination.provider.displayName)…", detail: nil, kind: .thinking)
        if provider == .openai {
            request("turn/interrupt", ["threadId": thread, "turnId": sourceTurn]) { [weak self] response in
                guard let self, self.providerHandoff?.token == handoff.token,
                      let failure = response["error"] as? JSON else { return }
                self.failProviderHandoff(handoff, failure["message"] as? String ?? "O Codex não confirmou a interrupção.")
            }
        } else {
            activeCLIProcess?.interrupt()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
            self?.failProviderHandoff(handoff, "O motor não confirmou a troca de provedor no tempo esperado. O histórico foi preservado.")
        }
    }

    private func failProviderHandoff(_ handoff: ProviderHandoff, _ message: String) {
        guard providerHandoff?.token == handoff.token else { return }
        providerHandoff = nil
        if activeTasks[handoff.source.threadId] == nil { busy = false; resetActivityState() }
        error = message
    }

    static func providerContinuationPrompt(original: String, messages: [Message], sourceTurnID: String?, mode: Int = 0,
                                           projectWriteScope: ProjectWriteScope? = nil) -> String {
        func bounded(_ value: String, limit: Int) -> String {
            guard value.count > limit else { return value }
            return String(value.prefix(limit / 3)) + "\n[… trecho intermediário no histórico do chat …]\n"
                + String(value.suffix(limit * 2 / 3))
        }
        let conversation = messages
            .filter { $0.kind == .text && ["Você", "WisdAI", "WisdCode"].contains($0.author) }
            .suffix(24)
            .map { "\($0.author): \(bounded($0.text, limit: 900))" }.joined(separator: "\n")
        let progress = messages
            .filter { $0.turnId == sourceTurnID && $0.kind == .text && $0.author == "WisdAI" }
            .map(\.text).joined(separator: "\n\n")
        let operations = messages
            .filter { $0.turnId == sourceTurnID && $0.kind.isAction && $0.status == "concluído" }
            .suffix(12)
            .map { bounded([$0.text, $0.detail, $0.output].compactMap { $0 }.joined(separator: "\n"), limit: 500) }
            .joined(separator: "\n")
        let verifyWorkspace = mode == 1
            ? "\nAntes de editar, examine os arquivos envolvidos e o diff atual de cada repositório relevante. Preserve alterações já feitas e aplique apenas o trabalho restante dentro das pastas autorizadas."
            : ""
        let paths: String
        if mode == 1, let projectWriteScope {
            let directories = [projectWriteScope.cwd] + projectWriteScope.additionalPaths
            paths = "\nPastas autorizadas para escrita:\n" + directories.map { "- \($0)" }.joined(separator: "\n")
        } else {
            paths = ""
        }
        return """
        Continue a mesma tarefa\(mode == 0 ? " somente em leitura" : " com as permissões do turno anterior"). Use a instrução original e o histórico abaixo como contexto. Preserve o trabalho concluído e retome no primeiro ponto incompleto. Verifique efeitos incertos antes de considerar qualquer repetição.\(verifyWorkspace)\(paths)

        Instrução original:
        \(bounded(original, limit: 12000))

        Histórico recente deste chat:
        \(conversation)

        Progresso visível do turno interrompido:
        \(bounded(progress, limit: 10000))

        Operações concluídas no turno interrompido:
        \(operations)
        """
    }

    private func resumeProviderHandoff(_ handoff: ProviderHandoff) {
        guard providerHandoff?.token == handoff.token, selected == handoff.source.threadId,
              pendingApprovals.isEmpty else {
            failProviderHandoff(handoff, "O chat ou as aprovações mudaram durante a troca. O histórico foi preservado.")
            return
        }
        let thread = handoff.source.threadId
        let destination = handoff.destination
        guard !handoff.requiresPinnedProject || matchesCurrentWriteScope(handoff.projectWriteScope) else {
            failProviderHandoff(handoff, Self.providerHandoffProjectChanged)
            return
        }
        let cwd = handoff.cwd.isEmpty ? FileManager.default.homeDirectoryForCurrentUser.path : handoff.cwd
        let instruction = Self.providerContinuationPrompt(
            original: handoff.originalInstruction, messages: messages, sourceTurnID: handoff.source.turnId,
            mode: min(handoff.mode, mode), projectWriteScope: handoff.projectWriteScope
        )
        persistCurrentMessages()
        busy = true
        if destination.provider != .openai {
            let path = destination.provider == .claude ? verifiedClaudeCLI
                : destination.cliPath ?? AgentCLIAuthenticator.locateCLI(for: .gemini)
            guard let cli = path,
                  FileManager.default.isExecutableFile(atPath: cli) else {
                failProviderHandoff(handoff, "A CLI oficial de \(destination.provider.displayName) deixou de estar disponível.")
                return
            }
            providerHandoff = nil
            localDataRef?.setActiveAccount(id: destination.id)
            selectedAccount = destination
            self.loadModels()
            selectedModel = handoff.model
            activeTurnMetadataByThread.removeValue(forKey: thread)
            executeCLITurn(id: thread, task: handoff.source.prompt, instruction: instruction, model: handoff.model,
                           projectURL: URL(fileURLWithPath: cwd), cliPath: cli, skipAddingUserMessage: true,
                           accountID: destination.id, providerContinuation: handoff.originalInstruction,
                           permissionsOverride: handoff.mode, projectWriteScopeOverride: handoff.projectWriteScope,
                           freshProviderSession: handoff.sourceProvider != destination.provider && handoff.projectWriteScope != nil,
                           automaticInSandbox: handoff.automaticSandboxApproval)
            return
        }
        let prepare = { [weak self] in
            guard let self, self.providerHandoff?.token == handoff.token else { return }
            Task { @MainActor in
                await self.resumeOnCodex(handoff, instruction: instruction, cwd: cwd)
            }
        }
        if destination.profileDirectory == backendProfile && ready {
            prepare()
        } else {
            connectProfile(destination.profileDirectory) { [weak self] ready in
                if ready { prepare() }
                else { self?.failProviderHandoff(handoff, "O perfil Codex selecionado não ficou disponível.") }
            }
        }
    }

    private func resumeOnCodex(_ handoff: ProviderHandoff, instruction: String, cwd: String) async {
        let account = handoff.destination
        let thread = handoff.source.threadId
        func verifyHandoff() throws {
            guard providerHandoff?.token == handoff.token, selected == thread, pendingApprovals.isEmpty,
                  backendProfile == account.profileDirectory else {
                throw RecoveryFailure.message("A conta, o chat ou as aprovações mudaram durante a troca.")
            }
            guard !handoff.requiresPinnedProject || matchesCurrentWriteScope(handoff.projectWriteScope) else {
                throw RecoveryFailure.message(Self.providerHandoffProjectChanged)
            }
        }
        do {
            try verifyHandoff()
            var sessions = try await recoveryRPC("accountSession/list", [:])
            try verifyHandoff()
            let listed = sessions["sessions"] as? [JSON] ?? []
            if let candidate = listed.first(where: {
                $0["sessionId"] as? String == account.sessionID &&
                    $0["selectedWorkspaceAccountId"] as? String == account.workspaceID
            }), candidate["isActive"] as? Bool != true,
               let session = account.sessionID, let workspace = account.workspaceID {
                _ = try await recoveryRPC("accountSession/switch", ["sessionId": session, "accountId": workspace, "allowBrowserLogin": false])
                try verifyHandoff()
                sessions = try await recoveryRPC("accountSession/list", [:])
                try verifyHandoff()
            }
            guard let active = (sessions["sessions"] as? [JSON])?.first(where: { $0["isActive"] as? Bool == true }),
                  let sessionID = active["sessionId"] as? String, sessionID == account.sessionID,
                  let workspaceID = active["selectedWorkspaceAccountId"] as? String, workspaceID == account.workspaceID else {
                throw RecoveryFailure.message("O motor não confirmou a conta Codex escolhida. Nenhum pedido foi enviado.")
            }
            let catalog = Self.parseModels(try await recoveryRPC("model/list", [:]))
            try verifyHandoff()
            guard catalog.contains(where: { $0.id == handoff.model }) else {
                throw RecoveryFailure.message("O modelo escolhido não está disponível na sessão Codex confirmada.")
            }
            let effectiveMode = min(max(min(handoff.mode, mode), 0), 2)
            let safety: JSON = ["cwd": cwd, "sandbox": ["read-only", "workspace-write", "danger-full-access"][effectiveMode],
                                "approvalPolicy": ProjectWriteScope.codexApprovalPolicy(mode: effectiveMode,
                                    automaticInSandbox: handoff.automaticSandboxApproval, scope: handoff.projectWriteScope)]
            var resume = safety
            resume["threadId"] = thread
            let attempt = try await recoveryRPCEnvelope("thread/resume", resume)
            try verifyHandoff()
            let result: JSON
            if let resumed = attempt["result"] as? JSON {
                result = resumed
            } else {
                let message = (attempt["error"] as? JSON)?["message"] as? String ?? ""
                guard Self.isMissingCodexThread(message) else {
                    throw RecoveryFailure.message(message.isEmpty ? "O Codex não confirmou a retomada do chat." : message)
                }
                result = try await recoveryRPC("thread/start", safety)
                try verifyHandoff()
            }
            guard let native = result["thread"] as? JSON, let id = native["id"] as? String else {
                throw RecoveryFailure.message("O Codex não confirmou a conversa de destino.")
            }
            accountChoices = [AccountChoice(id: sessionID, label: active["email"] as? String ?? account.name,
                                            active: true, workspaceID: workspaceID)]
            localDataRef?.setActiveAccount(id: account.id)
            selectedAccount = account
            self.models = catalog
            selectedModel = handoff.model
            if id != thread {
                guard migrateThreadID(from: thread, to: id, preserveCLISession: true) else {
                    throw RecoveryFailure.message("Não foi possível preservar o histórico na troca de conta.")
                }
                queuedFollowUpInstructionsByThread[id] = queuedFollowUpInstructionsByThread.removeValue(forKey: thread)
            }
            let turns = native["turns"] as? [JSON]
            loadedHistories.insert(id)
            knownLastTurns[id] = turns?.last?["id"] as? String
            resumed = id
            providerHandoff = nil
            activeTurnMetadataByThread.removeValue(forKey: thread)
            startTurn(id, handoff.source.prompt, instructionOverride: instruction, modelOverride: handoff.model,
                      cwdOverride: cwd, skipAddingUserMessage: true,
                      continuation: TurnContinuation(mode: effectiveMode, effort: "default", originalInstruction: handoff.originalInstruction,
                                                     projectWriteScope: handoff.projectWriteScope,
                                                     automaticSandboxApproval: handoff.automaticSandboxApproval))
        } catch {
            failProviderHandoff(handoff, error.localizedDescription)
        }
    }

    static func isMissingCodexThread(_ message: String) -> Bool {
        let text = message.lowercased()
        return text.contains("no rollout found") || text.contains("thread not found") || text.contains("no thread found")
    }

    static func claudeWasInterrupted(exitStatus: Int32, signal: Bool, completed: Bool) -> Bool {
        !completed && (signal ? exitStatus == SIGINT : exitStatus == 128 + SIGINT)
    }

    func activateAccount(_ account: AIAccount, force: Bool = false) {
        if !force {
            guard canSelectAccount(account) else {
                error = "Aguarde as tarefas em execução antes de trocar a sessão do motor."
                return
            }
        }
        if account.provider == .openai, account.profileDirectory != backendProfile {
            guard !busy || canParkCurrentBackend, !scheduledBusy, !accountBusy, !recovery.isRecovering else { return }
            let park = canParkCurrentBackend
            accountBusy = true
            let previous = backendProfile
            let profiles = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                         appropriateFor: nil, create: false))
                .map { $0.appendingPathComponent("WisdAI/CodexProfiles", isDirectory: true) }
                .flatMap { try? FileManager.default.contentsOfDirectory(atPath: $0.path) } ?? []
            let candidates: [String?] = [account.profileDirectory] + profiles
                .filter { UUID(uuidString: $0) != nil && $0 != account.profileDirectory && $0 != previous }
                .sorted().map(Optional.some)
            func verify(_ index: Int) {
                guard candidates.indices.contains(index) else {
                    connectProfile(previous) { [weak self] _ in
                        self?.accountBusy = false
                        self?.refreshAccount()
                        self?.error = "Nenhum perfil confirmou a conta escolhida. Nenhum pedido foi enviado."
                    }
                    return
                }
                let candidate = candidates[index]
                connectProfile(candidate, parkCurrent: index == 0 && park) { [weak self] ready in
                    guard let self else { return }
                    guard ready else { verify(index + 1); return }
                    self.request("accountSession/list", [:]) { [weak self] response in
                        guard let self else { return }
                        let sessions = ((response["result"] as? JSON)?["sessions"] as? [JSON]) ?? []
                        guard let active = sessions.first(where: { $0["isActive"] as? Bool == true }),
                              let sessionID = active["sessionId"] as? String,
                              let workspaceID = active["selectedWorkspaceAccountId"] as? String,
                              workspaceID == account.workspaceID,
                              let email = active["email"] as? String, email.contains("@"),
                              email.caseInsensitiveCompare(account.emailOrIdentity) == .orderedSame else {
                            verify(index + 1)
                            return
                        }
                        var confirmed = account
                        confirmed.profileDirectory = candidate
                        confirmed.sessionID = sessionID
                        self.localDataRef?.addAccount(confirmed)
                        self.accountChoices = [AccountChoice(id: sessionID, label: email, active: true, workspaceID: workspaceID)]
                        self.accountBusy = false
                        self.activateAccount(confirmed, force: true)
                        self.refreshAccount()
                        self.refresh()
                    }
                }
            }
            verify(0)
            return
        }
        localDataRef?.setActiveAccount(id: account.id)
        selectedAccount = account
        applyCatalogSelection(account)
        if account.provider == .openai, let sessionID = account.sessionID,
           let choice = accountChoices.first(where: { $0.id == sessionID && $0.workspaceID == account.workspaceID }) {
            if !choice.active { switchAccount(choice) } else { loadModels() }
        } else {
            loadModels()
        }
    }

    func continueWithAccount(_ account: AIAccount, for threadId: String?) {
        limitAlertAccount = nil
        activateAccount(account)
        if let threadId { recovery.retry(threadId) }
    }

    func recoveryRPCEnvelope(_ method: String, _ params: JSON) async throws -> JSON {
        try await withCheckedThrowingContinuation { continuation in
            var completed = false
            request(method, params) { response in
                guard !completed else { return }; completed = true
                continuation.resume(returning: response)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 30) {
                guard !completed else { return }; completed = true
                continuation.resume(throwing: RecoveryFailure.message("Sem confirmação do motor. A operação não será reenviada automaticamente."))
            }
        }
    }
    func recoveryRPC(_ method: String, _ params: JSON) async throws -> JSON {
        let response = try await recoveryRPCEnvelope(method, params)
        guard let result = response["result"] as? JSON else {
            throw RecoveryFailure.message((response["error"] as? JSON)?["message"] as? String ?? "O motor não confirmou a operação.")
        }
        return result
    }
    func applyRecoverySession(_ reply: JSON, models: [ModelChoice]) {
        modelRequestID = UUID()
        accountChoices = (reply["sessions"] as? [JSON] ?? []).compactMap { raw in
            guard let id = raw["sessionId"] as? String, let route = raw["selectedWorkspaceAccountId"] as? String else { return nil }
            return AccountChoice(id: id, label: raw["email"] as? String ?? "ChatGPT", active: raw["isActive"] as? Bool ?? false, workspaceID: route)
        }
        localDataRef?.syncSessions(accountChoices, profile: backendProfile)
        selectedAccount = localDataRef?.aiAccounts.first { $0.isActive && $0.supportsExecution }
        self.models = models; modelsLoading = false
        selectedModel = models.first(where: \.isDefault)?.id ?? models.first?.id ?? "auto"
        if let account = selectedAccount { localDataRef?.syncModels(accountID: account.id, models: models.map(\.id), source: "Codex model/list") }
        account = accountChoices.first(where: \.active)?.label ?? account
        quota = []; usageWindows = []; creditBalance = nil; resetCredits = nil; plan = nil; accountIdentity = nil
        resumed = nil
    }
    func recoveryTurnStarted(_ record: RecoveryCheckpoint, turnID: String, model: ModelChoice) {
        selectedModel = model.id
        activeTasks[record.threadID] = ActiveThreadTask(threadId: record.threadID, turnId: turnID, prompt: record.task,
                                                      accountId: selectedAccount?.id, accountName: account, modelName: model.id)
        if selected == record.threadID {
            busy = true; self.turnID = turnID; resumed = record.threadID
            messages.append(Message(author: "Sistema", text: "Tarefa retomada no mesmo chat: \(account) · \(model.name). As etapas confirmadas permanecem no histórico."))
            error = nil
        }
    }

    func request(_ method: String, _ parameters: JSON, completion: @escaping (JSON) -> Void) {
        if let transport { transport(method, parameters, completion); return }
        counter += 1
        pending[counter] = completion
        write(["id": counter, "method": method, "params": parameters])
    }

    private func writeDirect(_ value: JSON, to input: FileHandle) throws {
        let data = try JSONSerialization.data(withJSONObject: value)
        try input.write(contentsOf: data + Data([10]))
    }

    private func write(_ value: JSON) {
        do {
            guard let input else { throw CocoaError(.fileWriteUnknown) }
            try writeDirect(value, to: input)
        } catch {
            disconnected()
        }
    }

    func accept(_ response: JSON) -> JSON? {
        if let failure = response["error"] as? JSON {
            error = failure["message"] as? String ?? "O motor WisdCode recusou a solicitação."
            return nil
        }
        return response["result"] as? JSON
    }

    func receive(_ line: Data) {
        guard let message = (try? JSONSerialization.jsonObject(with: line)) as? JSON else { return }
        guard let method = message["method"] as? String else {
            if let id = message["id"] as? Int { pending.removeValue(forKey: id)?(message) }
            return
        }
        let parameters = message["params"] as? JSON ?? [:]
        if let id = message["id"] {
            if !handleApproval(method, parameters, id) {
                write(["id": id, "error": ["code": -32601, "message": "Interação indisponível neste cliente."]])
            }
            return
        }
        switch method {
        case "account/updated":
            if sessionsBeforeAdditionalLogin == nil { accountChanged() }
            return
        case "account/login/completed":
            guard let loginID, parameters["loginId"] as? String == loginID else { return }
            self.loginID = nil
            guard parameters["success"] as? Bool == true else {
                restoreProfileAfterLoginFailure(parameters["error"] as? String ?? "O login não foi concluído.")
                return
            }
            if let previous = sessionsBeforeAdditionalLogin {
                request("accountSession/list", [:]) { [weak self] response in
                    guard let self else { return }
                    let data = response["result"] as? JSON ?? [:]
                    guard let sessions = data["sessions"] as? [JSON],
                          let active = sessions.first(where: { $0["isActive"] as? Bool == true }),
                          let id = active["sessionId"] as? String, !previous.contains(id),
                          let email = active["email"] as? String, !email.isEmpty,
                          !(self.localDataRef?.aiAccounts.contains {
                              $0.provider == .openai && $0.sessionID != nil &&
                              $0.emailOrIdentity.caseInsensitiveCompare(email) == .orderedSame
                          } ?? false) else {
                        self.restoreProfileAfterLoginFailure("Nenhuma conta distinta foi confirmada. Escolha a outra conta no ChatGPT.")
                        return
                    }
                    self.sessionsBeforeAdditionalLogin = nil
                    self.loginReturnProfile = nil
                    self.accountBusy = false
                    self.accountChanged()
                }
            } else {
                accountBusy = false
                accountChanged()
            }
            return
        case "account/rateLimits/updated":
            ingestRateLimitsPayload(parameters)
            return
        case "thread/tokenUsage/updated":
            if let usage = parameters["tokenUsage"] as? JSON,
               let lastTokens = (usage["last"] as? JSON)?["totalTokens"] as? Int,
               let acc = selectedAccount ?? localDataRef?.activeAccount {
                let activeMod = selectedModel != "auto" ? selectedModel : acc.currentModel
                quotaStore.recordTokenUsage(accountID: acc.id, modelID: activeMod, tokens: lastTokens)
            }
            return
        default:
            break
        }
        if method == "turn/completed", let id = parameters["threadId"] as? String,
           let callback = scheduledThreads.removeValue(forKey: id) {
            let turn = parameters["turn"] as? JSON
            let success = turn?["status"] as? String == "completed"
            let failure = (turn?["error"] as? JSON)?["message"] as? String
            callback(success, id, failure)
            refresh()
            return
        }
        let eventThreadId = parameters["threadId"] as? String
        let busThreadId = eventThreadId ?? selected ?? ""
        let eventTurnID = parameters["turnId"] as? String
            ?? (parameters["turn"] as? JSON)?["id"] as? String
            ?? (eventThreadId == nil || eventThreadId == selected ? turnID : nil)
            ?? ""
        if let thread = eventThreadId, let active = activeTasks[thread]?.turnId,
           !eventTurnID.isEmpty, active != eventTurnID,
           method == "item/started" || method == "item/completed" { return }
        switch method {
        case "turn/started":
            recordActivity(threadId: eventThreadId, note: "Pensando…", detail: nil, kind: .thinking)
            if !busThreadId.isEmpty {
                publishExecutionEvent(threadId: busThreadId, turnId: eventTurnID, kind: .agentConnected, title: "Agente conectado")
            }
        case "item/started":
            if let item = parameters["item"] as? JSON {
                if eventThreadId == nil || eventThreadId == selected { upsert(item) }
                let itemType = item["type"] as? String ?? ""
                switch itemType {
                case "commandExecution":
                    let cmd = item["command"] as? String
                    recordActivity(threadId: eventThreadId, note: "Executando comando…", detail: cmd, kind: .command)
                    if !busThreadId.isEmpty {
                        publishExecutionEvent(threadId: busThreadId, turnId: eventTurnID, kind: .commandStarted, title: "Executando comando", detail: cmd, commandLine: cmd)
                        if let cmd, Self.commandLooksLikeTestRun(cmd) {
                            publishExecutionEvent(threadId: busThreadId, turnId: eventTurnID, kind: .testStarted, title: "Executando testes", detail: cmd, commandLine: cmd)
                        }
                    }
                case "fileChange":
                    let changes = item["changes"] as? [JSON] ?? []
                    let firstPath = changes.first?["path"] as? String
                    let paths = changes.compactMap { ($0["path"] as? String).map { URL(fileURLWithPath: $0).lastPathComponent } }.joined(separator: ", ")
                    recordActivity(threadId: eventThreadId, note: paths.isEmpty ? "Editando arquivos…" : "Editando \(paths)…", detail: paths.isEmpty ? nil : paths, kind: .fileChange)
                    if !busThreadId.isEmpty {
                        publishExecutionEvent(threadId: busThreadId, turnId: eventTurnID, kind: .toolStarted, title: "Editando \(paths.isEmpty ? "arquivos" : paths)", detail: paths, filePath: firstPath)
                    }
                case "mcpToolCall":
                    let tool = item["tool"] as? String ?? "ferramenta"
                    let server = item["server"] as? String
                    let desc = server != nil ? "\(server!) · \(tool)" : tool
                    recordActivity(threadId: eventThreadId, note: "Executando \(desc)…", detail: desc, kind: .tool)
                    if !busThreadId.isEmpty {
                        publishExecutionEvent(threadId: busThreadId, turnId: eventTurnID, kind: .toolStarted, title: desc, detail: desc)
                    }
                case "webSearch":
                    let query = item["query"] as? String
                    recordActivity(threadId: eventThreadId, note: "Pesquisando na web…", detail: query, kind: .search)
                case "reasoning":
                    recordActivity(threadId: eventThreadId, note: "Pensando…", detail: nil, kind: .thinking)
                case "plan":
                    recordActivity(threadId: eventThreadId, note: "Organizando etapas…", detail: nil, kind: .generic)
                case "agentMessage":
                    recordActivity(threadId: eventThreadId, note: "Escrevendo resposta…", detail: nil, kind: .response)
                default:
                    break
                }
            }
        case "item/completed":
            if let item = parameters["item"] as? JSON {
                if eventThreadId == nil || eventThreadId == selected {
                    upsert(item)
                    completeActivityStep(threadId: eventThreadId)
                    persistCurrentMessages()
                } else if let thread = eventThreadId, !eventTurnID.isEmpty,
                          activeTasks[thread]?.turnId == eventTurnID,
                          item["type"] as? String == "agentMessage",
                          let reply = historyMessage(item, turnId: eventTurnID) {
                    var saved = ChatStorage.shared.loadMessages(for: thread)
                    Self.mergeCompletedAssistantMessage(reply, into: &saved)
                    ChatStorage.shared.saveMessages(saved, for: thread)
                }
                if !busThreadId.isEmpty {
                    let itemType = item["type"] as? String ?? ""
                    let exitCode = item["exitCode"] as? Int
                    let ok = (item["status"] as? String) != "failed" && (exitCode == nil || exitCode == 0)
                    switch itemType {
                    case "commandExecution":
                        let cmd = item["command"] as? String
                        publishExecutionEvent(threadId: busThreadId, turnId: eventTurnID, kind: .commandCompleted, title: "Comando concluído", detail: cmd, commandLine: cmd, exitCode: exitCode, succeeded: ok)
                        if let cmd, Self.commandLooksLikeTestRun(cmd) {
                            publishExecutionEvent(threadId: busThreadId, turnId: eventTurnID, kind: .testCompleted, title: "Testes concluídos", detail: cmd, commandLine: cmd, exitCode: exitCode, succeeded: ok)
                        }
                    case "fileChange":
                        let changes = item["changes"] as? [JSON] ?? []
                        for ch in changes {
                            if let p = ch["path"] as? String {
                                publishExecutionEvent(threadId: busThreadId, turnId: eventTurnID, kind: .fileModified, title: "Arquivo modificado: \(URL(fileURLWithPath: p).lastPathComponent)", filePath: p, succeeded: ok)
                            }
                        }
                    case "mcpToolCall":
                        let tool = item["tool"] as? String ?? "ferramenta"
                        publishExecutionEvent(threadId: busThreadId, turnId: eventTurnID, kind: .toolCompleted, title: "Ferramenta concluída: \(tool)", succeeded: ok)
                    default:
                        break
                    }
                }
            }
        case "item/agentMessage/delta":
            guard let item = parameters["itemId"] as? String, let delta = parameters["delta"] as? String else { return }
            if let eventThreadId, activeTasks[eventThreadId] != nil {
                activeTasks[eventThreadId]?.progressNote = "Escrevendo resposta…"
            }
            if selected == eventThreadId || (selected != nil && eventThreadId == nil) {
                if currentActivityNote != "Escrevendo resposta…" {
                    currentActivityNote = "Escrevendo resposta…"
                    currentActivityKind = .response
                }
                appendDelta(item, delta, author: "WisdAI", kind: .text, turnId: eventTurnID.isEmpty ? nil : eventTurnID)
            }
        case "item/commandExecution/outputDelta":
            guard let item = parameters["itemId"] as? String, let delta = parameters["delta"] as? String else { return }
            if selected == eventThreadId || (selected != nil && eventThreadId == nil) {
                if currentActivityNote != "Executando comando…" {
                    currentActivityNote = "Executando comando…"
                    currentActivityKind = .command
                }
                appendOutputDelta(item, delta)
            }
        case "item/fileChange/outputDelta":
            guard let item = parameters["itemId"] as? String, let delta = parameters["delta"] as? String else { return }
            if selected == eventThreadId || (selected != nil && eventThreadId == nil) {
                appendOutputDelta(item, delta)
            }
        case "item/plan/delta":
            guard let item = parameters["itemId"] as? String, let delta = parameters["delta"] as? String else { return }
            if selected == eventThreadId || (selected != nil && eventThreadId == nil) {
                appendDelta(item, delta, author: "WisdAI", kind: .plan, turnId: turnID)
                if let existing = streamedItems[item], let idx = messages.firstIndex(where: { $0.id == existing }) {
                    let parsed = parsePlanSteps(from: messages[idx].text)
                    if !parsed.isEmpty { messages[idx].steps = parsed }
                }
            }
        case "item/reasoning/summaryTextDelta":
            guard let item = parameters["itemId"] as? String, let delta = parameters["delta"] as? String else { return }
            if selected == eventThreadId || (selected != nil && eventThreadId == nil) {
                appendDelta(item, delta, author: "WisdAI", kind: .reasoning, turnId: turnID, subKind: "thought")
            }
        case "turn/completed":
            if let tid = eventThreadId, let running = activeTasks[tid]?.turnId,
               let observed = (parameters["turn"] as? JSON)?["id"] as? String, observed != running { return }
            if let tid = eventThreadId, let task = activeTasks[tid], task.turnId == nil,
               let observed = (parameters["turn"] as? JSON)?["id"] as? String,
               knownLastTurns[tid] == observed { return }
            if let tid = eventThreadId, let completedID = (parameters["turn"] as? JSON)?["id"] as? String {
                loadedHistories.insert(tid); knownLastTurns[tid] = completedID
            }
            let completedTurn = parameters["turn"] as? JSON
            let explicitModel = eventThreadId.map { explicitModelTurns.remove($0) != nil } ?? false
            if let handoff = providerHandoff, handoff.sourceProvider == .openai,
               eventThreadId == handoff.source.threadId, completedTurn?["id"] as? String == handoff.source.turnId {
                if completedTurn?["status"] as? String == "interrupted" {
                    finishCodexHandoffSource(handoff.source.threadId)
                    resumeProviderHandoff(handoff)
                    return
                }
                providerHandoff = nil
            }
            if let handoff = modelHandoff, eventThreadId == handoff.checkpoint.threadID,
               completedTurn?["id"] as? String == handoff.sourceTurnID {
                modelHandoff = nil
                if completedTurn?["status"] as? String == "interrupted" {
                    finishCodexHandoffSource(handoff.checkpoint.threadID)
                    resumeModelHandoff(handoff)
                    return
                }
            }
            var failureMessage: String? = nil
            if let turn = parameters["turn"] as? JSON, let failure = turn["error"] as? JSON {
                failureMessage = failure["message"] as? String ?? "A tarefa falhou."
            }

            if !explicitModel, let tid = eventThreadId,
               let turn = parameters["turn"] as? JSON, turn["status"] as? String == "failed",
               let failure = turn["error"] as? JSON {
                let classified = ProviderLimit.classify(failure)
                let lowerFail = (failureMessage ?? "").lowercased()
                let isUnsupportedModel = lowerFail.contains("is not supported")
                    || lowerFail.contains("model_not_found")
                    || lowerFail.contains("unsupported model")
                let isLimit = classified != nil ||
                              lowerFail.contains("usage limit") ||
                              lowerFail.contains("quota") ||
                              lowerFail.contains("tokens") ||
                              isUnsupportedModel
                if isLimit {
                    let taskToRun = activeTasks[tid]?.prompt ?? messages.last(where: { $0.author == "Você" })?.text ?? ""
                    let failedModelName = activeTasks[tid]?.modelName
                    let kind = isUnsupportedModel ? .model : (classified ?? .account)
                    let delay = UsageQuotaStore.parseRetryDelaySeconds(from: failureMessage ?? "") ?? (kind == .account ? 900 : 300)
                    activeTasks.removeValue(forKey: tid)
                    recovery.finished(tid)
                    if selected == tid, !taskToRun.isEmpty && autoFallbackToNextAccount(
                        forTask: taskToRun,
                        onThread: tid,
                        failedModel: failedModelName,
                        limitKind: kind,
                        until: Date().addingTimeInterval(delay),
                        reason: failureMessage,
                        skipAddingUserMessage: true
                    ) {
                        return
                    }
                }
                if recovery.failed(threadID: tid, turnID: turn["id"] as? String, failure: failure) {
                    if selected == tid, activeTasks[tid] == nil { turnID = nil; error = nil }
                    return
                }
            }
            if let tid = eventThreadId {
                if let taskInfo = activeTasks[tid], let accId = taskInfo.accountId {
                    quotaStore.recordTokenUsage(accountID: accId, modelID: taskInfo.modelName, tokens: 0, incrementRequest: true)
                }
                activeTasks.removeValue(forKey: tid)
                recovery.finished(tid)
                if selected != tid {
                    unseenCompletedThreads.insert(tid)
                }
            }
            if let tid = eventThreadId, selected != tid, let turn = parameters["turn"] as? JSON {
                let completedID = turn["id"] as? String ?? ""
                switch turn["status"] as? String {
                case "completed":
                    let final = (turn["items"] as? [JSON])?.last(where: { $0["type"] as? String == "agentMessage" })?["text"] as? String
                    publishExecutionEvent(threadId: tid, turnId: completedID, kind: .taskCompleted,
                                          title: "Execução concluída", detail: final, succeeded: true)
                case "failed":
                    publishExecutionEvent(threadId: tid, turnId: completedID, kind: .taskFailed,
                                          title: "Falha na execução", detail: failureMessage, succeeded: false)
                case "interrupted":
                    publishExecutionEvent(threadId: tid, turnId: completedID, kind: .taskCancelled,
                                          title: "Execução interrompida", succeeded: false)
                default:
                    break
                }
            }
            if selected == eventThreadId || eventThreadId == nil {
                resetActivityState()
                sentAttachments = []
                busy = false
                let completedTurnID = turnID
                turnID = nil
                if let failureMessage {
                    error = failureMessage
                }
                if !busThreadId.isEmpty {
                    let finalReply = messages.last(where: {
                        ($0.turnId == completedTurnID || completedTurnID == nil) && ($0.author == "WisdAI" || $0.author == "WisdCode") && $0.kind == .text
                    })?.text
                    if let fail = failureMessage ?? error, !fail.isEmpty {
                        publishExecutionEvent(threadId: busThreadId, turnId: completedTurnID ?? "", kind: .taskFailed, title: "Falha na execução", detail: fail, succeeded: false)
                    } else {
                        publishExecutionEvent(threadId: busThreadId, turnId: completedTurnID ?? "", kind: .taskCompleted, title: "Execução concluída", detail: finalReply, succeeded: true)
                    }
                }
                if ready { refreshQuota() }
                refresh()
                if !busThreadId.isEmpty {
                    drainQueuedFollowUpIfAny(for: busThreadId)
                }
            }
        default:
            break
        }
    }

    private func finishCodexHandoffSource(_ thread: String) {
        if let source = activeTasks.removeValue(forKey: thread), let id = source.accountId {
            quotaStore.recordTokenUsage(accountID: id, modelID: source.modelName, tokens: 0, incrementRequest: true)
        }
        recovery.finished(thread)
        resetActivityState()
        sentAttachments = []
        busy = false
        turnID = nil
    }

    private func disconnected() {
        modelHandoff = nil
        providerHandoff = nil
        explicitModelTurns.removeAll()
        recovery.disconnected()
        ready = false
        busy = false
        turnID = nil
        error = "A conexão com o motor WisdCode foi encerrada."
        pending.removeAll()
        scheduledBusy = false
        let callbacks = Array(scheduledThreads)
        scheduledThreads.removeAll()
        callbacks.forEach { $0.value(false, $0.key, "A conexão com o motor WisdCode foi encerrada.") }
    }

    func runScheduled(_ task: ScheduledTask, completion: @escaping (Bool, String?, String?) -> Void) {
        guard ready, !accountBusy, !scheduledBusy, !recovery.journal.records.values.contains(where: { ["queued", "waiting", "dispatching"].contains($0.phase) }), accountIdentity == task.accountID else {
            completion(false, nil, "Conta desconectada ou ocupada.")
            return
        }
        scheduledBusy = true
        let finished: (Bool, String?, String?) -> Void = { [weak self] success, threadID, failure in
            self?.scheduledBusy = false
            completion(success, threadID, failure)
        }
        request("thread/start", ["cwd": task.folder, "sandbox": "read-only", "approvalPolicy": "never"]) { [weak self] response in
            guard let self, self.accountIdentity == task.accountID else {
                finished(false, nil, "Conta alterada antes da execução.")
                return
            }
            guard let thread = (response["result"] as? JSON)?["thread"] as? JSON,
                  let id = thread["id"] as? String else {
                let message = (response["error"] as? JSON)?["message"] as? String
                finished(false, nil, message ?? "Não foi possível iniciar a conversa.")
                return
            }
            self.scheduledThreads[id] = finished
            self.request("turn/start", ["threadId": id, "approvalPolicy": "never",
                                       "sandboxPolicy": ["type": "readOnly"],
                                       "input": [["type": "text", "text": task.prompt, "textElements": []]]]) { [weak self] result in
                guard let self else { return }
                if result["result"] == nil {
                    let message = (result["error"] as? JSON)?["message"] as? String
                    self.scheduledThreads.removeValue(forKey: id)?(false, id, message ?? "Falha ao iniciar a tarefa.")
                }
            }
        }
    }

    func reviewChanges() {
        guard ready, !busy, !accountBusy, let project else { return }
        newConversation()
        streamedItems = [:]
        messages.append(Message(author: "Você", text: "Revisar alterações locais"))
        busy = true
        request("thread/start", ["cwd": project.path, "sandbox": "read-only", "approvalPolicy": "never"]) { [weak self] response in
            guard let self else { return }
            guard let id = (self.accept(response)?["thread"] as? JSON)?["id"] as? String else {
                self.busy = false
                return
            }
            self.selected = id
            self.resumed = id
            self.request("review/start", ["threadId": id, "target": ["type": "uncommittedChanges"]]) { [weak self] result in
                guard let self else { return }
                if let turn = self.accept(result)?["turn"] as? JSON {
                    self.turnID = turn["id"] as? String
                    if turn["status"] as? String == "completed" { self.busy = false }
                } else {
                    self.busy = false
                }
            }
        }
    }
}

@main
struct WisdAIApp: App {
    @AppStorage("wisdcode.appearance") private var appearance = "dark"
    @StateObject private var workspace = Workspace()
    @StateObject private var local = DesktopLocalData()
    @StateObject private var liveCoordinator = WisdLiveCoordinator()

    var body: some Scene {
        WindowGroup {
            DesktopView(workspace: workspace, local: local, liveCoordinator: liveCoordinator)
                .frame(minWidth: 820, minHeight: 600)
                .preferredColorScheme(appearance == "light" ? .light : appearance == "dark" ? .dark : nil)
                .task {
                    Workspace.cleanupObsoleteLegacyVoiceDefaults()
                    workspace.localDataRef = local
                    liveCoordinator.attachWorkspace(workspace)
                    if let active = local.activeAccount {
                        workspace.selectedAccount = active
                        if active.modelSelection != nil {
                            workspace.applyCatalogSelection(active)
                        } else if !UsageQuotaStore.isModelCompatible(workspace.selectedModel, with: active) || workspace.selectedModel == "auto" {
                            let valid = UsageQuotaStore.isModelCompatible(active.currentModel, with: active) && active.currentModel != "auto"
                                ? active.currentModel
                                : (active.models.first ?? active.provider.defaultModels.first ?? "auto")
                            workspace.selectedModel = valid
                        }
                    }
                    workspace.connect()
                    Task { await workspace.refreshAllQuotasNow(force: false) }
                    if let iconURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
                       let icon = NSImage(contentsOf: iconURL) {
                        NSApplication.shared.applicationIconImage = icon
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    Task { await workspace.refreshAllQuotasNow(force: false) }
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in
                    workspace.persistCurrentMessages()
                    ChatStorage.shared.checkpoint()
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    liveCoordinator.stopLiveSession()
                    workspace.shutdownGracefully()
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1440, height: 900)
    }
}
