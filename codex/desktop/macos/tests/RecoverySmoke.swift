import Foundation

@MainActor
final class RecoveryFixture {
    let root: URL
    var active = "a"
    var sessions = ["a", "b"]
    var started: [JSON] = []
    var requests: [String] = []
    var turnStatus = "failed"
    var unknownOperation = false
    var denySwitch = false
    var changeProjectOnResume = false
    var rejectNextStart: String?
    var catalog: [String: [String]] = ["a": ["model-one", "model-two"], "b": ["model-three"]]
    var activeTurn = "original"
    lazy var workspace: Workspace = {
        let workspace = Workspace(recoveryURL: root.appendingPathComponent("journal/checkpoints.json")) { [unowned self] method, params, completion in
            self.respond(method, params, completion)
        }
        workspace.ready = true; workspace.automaticFallback = true; workspace.mode = 1
        workspace.project = root.appendingPathComponent("project"); workspace.selected = "thread"
        workspace.accountChoices = [AccountChoice(id: "a", label: "A", active: true, workspaceID: "workspace-a"), AccountChoice(id: "b", label: "B", active: false, workspaceID: "workspace-b")]
        return workspace
    }()
    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("wisdai-recovery-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("project"), withIntermediateDirectories: true)
        let git = Process(); git.executableURL = URL(fileURLWithPath: "/usr/bin/git"); git.arguments = ["init", "-q", root.appendingPathComponent("project").path]
        try git.run(); git.waitUntilExit(); precondition(git.terminationStatus == 0)
        try "completed-once\n".write(to: root.appendingPathComponent("project/done.txt"), atomically: true, encoding: .utf8)
    }
    func prepare(accepted: Bool = true, ephemeral: Bool = false, mode: Int = 1, automaticSandboxApproval: Bool = false) throws {
        try workspace.recovery.begin(threadID: "thread", task: "ORIGINAL TASK MUST NOT BE REPLAYED", inputs: [["type": "text", "text": "ORIGINAL TASK MUST NOT BE REPLAYED"]],
                                     mode: mode, effort: "high", cwd: root.appendingPathComponent("project").path, ephemeral: ephemeral, model: "model-one", baselineTurnID: "original", baselineKnown: true,
                                     projectWriteScope: mode == 1 ? workspace.currentProjectWriteScope(root.appendingPathComponent("project").path) : nil,
                                     automaticSandboxApproval: automaticSandboxApproval)
        if accepted { workspace.recovery.accepted("thread", turnID: "original") }
    }
    func respond(_ method: String, _ params: JSON, _ completion: (JSON) -> Void) {
        requests.append(method)
        var result: JSON = [:]
        switch method {
        case "thread/read":
            result = ["thread": ["id": "thread", "cwd": root.appendingPathComponent("project").path,
                                  "turns": [["id": activeTurn, "status": turnStatus, "items": [["id": "completed-write", "type": "fileChange", "status": unknownOperation ? "inProgress" : "completed"]]]]]]
        case "accountSession/list":
            result = ["sessions": sessions.map { ["sessionId": $0, "email": $0, "isActive": $0 == active, "selectedWorkspaceAccountId": "workspace-" + $0] as JSON }]
        case "accountSession/switch":
            if !denySwitch { active = params["sessionId"] as! String }
        case "model/list":
            result = ["data": (catalog[active] ?? []).map { ["id": $0, "model": $0, "displayName": $0, "supportedReasoningEfforts": ["low"], "isDefault": false] as JSON }]
        case "thread/resume":
            if changeProjectOnResume { try! "external change".write(to: root.appendingPathComponent("project/done.txt"), atomically: true, encoding: .utf8) }
        case "turn/start":
            started.append(params)
            if let next = rejectNextStart {
                rejectNextStart = nil
                completion(["error": ["message": "fixture", "data": ["codexErrorInfo": next]]]); return
            }
            activeTurn = "continued-\(started.count)"
            result = ["turn": ["id": activeTurn, "status": "inProgress"]]
        default: break
        }
        completion(["result": result])
    }
    func fail(_ kind: String = "rateLimitExceeded", turn: String? = "original") {
        precondition(workspace.recovery.failed(threadID: "thread", turnID: turn, failure: ["codexErrorInfo": kind, "message": "Fixture limit"]))
    }
    func settle() async throws {
        for _ in 0..<200 {
            if !workspace.recovery.isRecovering { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        throw RecoveryFailure.message("Recovery fixture timed out")
    }
    func prepareModelHandoff(mode: Int = 1, automaticSandboxApproval: Bool = false) throws {
        try prepare(mode: mode, automaticSandboxApproval: automaticSandboxApproval)
        let account = AIAccount(name: "Codex", provider: .openai)
        workspace.selectedAccount = account
        workspace.models = [ModelChoice(id: "model-two", name: "Model Two", efforts: ["high"], defaultEffort: "high", isDefault: false)]
        workspace.busy = true
        workspace.activeTasks["thread"] = ActiveThreadTask(threadId: "thread", turnId: "original", prompt: "ORIGINAL TASK",
                                                           accountId: account.id, modelName: "model-one")
        workspace.messages = [Message(author: "Você", text: "ORIGINAL TASK", turnId: "original"),
                              Message(author: "WisdAI", text: "Etapa 1 pronta: Prata-74", turnId: "original")]
    }

    func finishSourceTurn(status: String) throws {
        let terminal: JSON = ["method": "turn/completed", "params": ["threadId": "thread", "turn": ["id": "original", "status": status]]]
        workspace.receive(try JSONSerialization.data(withJSONObject: terminal))
    }
    func clean() { workspace.recovery.disconnected(); try? FileManager.default.removeItem(at: root) }
}

@main
struct RecoverySmoke {
    @MainActor static func main() async throws {
        let checkpoint = Workspace.hostedCheckpoint("SELO CANÁRIO-42\n001. Parte pronta.\n002. Texto incompleto")
        precondition(checkpoint == "SELO CANÁRIO-42\n001. Parte pronta.")
        precondition(Workspace.hostedCheckpoint("Uma frase pronta. Começo") == "Uma frase pronta.")
        precondition(Workspace.hostedCheckpoint("de uma frase") == "")
        let sourceChat = [ProviderTextChatClient.ChatMessage(role: "user", content: "Escreva 20 itens")]
        let resumedChat = Workspace.hostedContinuation(sourceChat, checkpoint: checkpoint)
        precondition(resumedChat.map(\.role) == ["user", "assistant", "user"])
        precondition(resumedChat[0].content == sourceChat[0].content && resumedChat[1].content == checkpoint)
        precondition(resumedChat[2].content.contains("Comece pelo item 002."))
        let domain = ProcessInfo.processInfo.processName
        precondition(domain == "WisdAIRecoverySmoke")
        UserDefaults.standard.removePersistentDomain(forName: domain)
        defer { UserDefaults.standard.removePersistentDomain(forName: domain) }
        for kind in ["contextWindowExceeded", "sessionBudgetExceeded", "sandboxError", "unauthorized", "badRequest", "misalignmentPolicyViolation"] {
            precondition(ProviderLimit.classify(["codexErrorInfo": kind, "message": "tokens quota 429 insufficient"]) == nil)
        }
        precondition(ProviderLimit.classify(["message": "too many tokens in context"]) == nil)
        precondition(ProviderLimit.classify(["message": "insufficient permissions"]) == nil)
        precondition(ProviderLimit.classify(["codexErrorInfo": "usageLimitExceeded"]) == .account)
        precondition(ProviderLimit.classify(["data": ["codexErrorInfo": "rateLimitExceeded"]]) == .model)
        do {
            let f = try RecoveryFixture()
            defer { f.clean() }
            try f.prepareModelHandoff()
            let events = [
                #"{"type":"stream_event","event":{"type":"message_start","message":{"id":"msg_test"}}}"#,
                #"{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Primeiro item"}}}"#,
                #"{"type":"assistant","message":{"id":"msg_test","content":[{"type":"text","text":"Primeiro item concluído."}]}}"#,
                #"{"type":"result","subtype":"success","is_error":false,"result":"Primeiro item concluído."}"#
            ]
            for event in events { f.workspace.handleCLILine(event, threadId: "thread", turnId: "original") }
            precondition(f.workspace.messages.filter { $0.text.contains("Primeiro item") }.map(\.text) == ["Primeiro item concluído."])
            precondition(Workspace.claudeWasInterrupted(exitStatus: 2, signal: true, completed: false))
            precondition(Workspace.claudeWasInterrupted(exitStatus: 130, signal: false, completed: false))
            precondition(!Workspace.claudeWasInterrupted(exitStatus: 130, signal: false, completed: true))
            precondition(!Workspace.claudeWasInterrupted(exitStatus: 1, signal: false, completed: false))
        }
        do {
            let f = try RecoveryFixture(); defer { f.clean() }; try f.prepareModelHandoff()
            let gemini = AIAccount(name: "Gemini", provider: .gemini, models: ["gemini-4-hydrogen-low", "gemini-4-hydrogen-high"])
            var otherCodex = AIAccount(name: "Outro Codex", provider: .openai, models: ["gpt-6-astra", "gpt-5.6-luna"])
            otherCodex.sessionID = "b"
            otherCodex.workspaceID = "workspace-b"
            otherCodex.profileDirectory = UUID().uuidString
            precondition(f.workspace.handoffModels(for: gemini) == gemini.models)
            precondition(f.workspace.handoffModels(for: otherCodex) == otherCodex.models)
            f.workspace.project = f.root
            precondition(f.workspace.handoffModels(for: gemini).isEmpty)
            try f.prepareModelHandoff(mode: 0)
            precondition(f.workspace.handoffModels(for: gemini) == gemini.models)
            for (source, destination) in [(AIProvider.openai, AIProvider.gemini), (.gemini, .openai)] {
                precondition(Workspace.providerHandoffMode(from: source, to: destination, sourceMode: 1, pinnedProject: true) == 1)
                precondition(Workspace.providerHandoffMode(from: source, to: destination, sourceMode: 1, pinnedProject: false) == nil)
                precondition(Workspace.providerHandoffMode(from: source, to: destination, sourceMode: 2, pinnedProject: true) == nil)
            }
            precondition(Workspace.providerHandoffMode(from: .openai, to: .claude, sourceMode: 1, pinnedProject: true) == nil)
            for (enabled, policy) in [(true, "proceed-in-sandbox"), (false, "request-review")] {
                let args = Workspace.antigravityProjectWriteArguments(automaticInSandbox: enabled)
                precondition(args.contains("--sandbox") && !args.contains("--dangerously-skip-permissions"))
                let settings = try JSONSerialization.jsonObject(with: Data(args.last!.utf8)) as? JSON
                precondition(settings?["allowNonWorkspaceAccess"] as? Bool == false)
                precondition(settings?["toolPermission"] as? String == policy)
            }
        }
        do {
            let f = try RecoveryFixture(); defer { f.clean() }
            let main = f.root.appendingPathComponent("project")
            let linked = f.root.appendingPathComponent("linked digest")
            try FileManager.default.createDirectory(at: linked, withIntermediateDirectories: false)
            let file = linked.appendingPathComponent("note.txt")
            try "before\n".write(to: file, atomically: true, encoding: .utf8)
            let mainBefore = try RecoveryWorkspace.digest(main.path)
            let combinedBefore = try RecoveryWorkspace.digest(main.path, additionalPaths: [linked.path])
            try "after\n".write(to: file, atomically: true, encoding: .utf8)
            let mainAfter = try RecoveryWorkspace.digest(main.path)
            let combinedAfter = try RecoveryWorkspace.digest(main.path, additionalPaths: [linked.path])
            precondition(combinedAfter != combinedBefore, "Linked file changes must invalidate the multi-folder fingerprint")
            precondition(mainAfter == mainBefore, "Linked file changes must preserve the main folder fingerprint")
            let withoutLinked = try RecoveryWorkspace.digest(main.path, additionalPaths: [])
            precondition(withoutLinked == mainAfter, "An empty additional folder list must preserve the legacy fingerprint")
        }
        do {
            let f = try RecoveryFixture(); defer { f.clean() }
            let main = f.root.appendingPathComponent("project")
            let linked = f.root.appendingPathComponent("companion repo")
            try FileManager.default.createDirectory(at: linked, withIntermediateDirectories: false)
            let local = DesktopLocalData()
            let project = ProjectItem(name: "Multi-root", path: main.path, additionalPaths: [linked.path, main.path, linked.path])
            local.projects = [project]
            f.workspace.localDataRef = local
            f.workspace.refreshResolvedProjectContext(inspectGit: false)
            try f.prepareModelHandoff(automaticSandboxApproval: true)
            guard let scope = f.workspace.recovery.journal.records["thread"]?.projectWriteScope else {
                preconditionFailure("Registered multi-folder project was not captured")
            }
            precondition(scope.additionalPaths == [ProjectWriteScope.canonicalPath(linked.path)])
            precondition(scope.antigravityArguments == ["--add-dir", scope.additionalPaths[0]])
            precondition(ProjectWriteScope.codexSandbox(mode: 0, scope: scope)["writableRoots"] == nil)
            precondition(ProjectWriteScope.codexApprovalPolicy(mode: 0, automaticInSandbox: true, scope: scope) == "on-request")
            precondition(ProjectWriteScope.codexApprovalPolicy(mode: 1, automaticInSandbox: true, scope: nil) == "on-request")
            let gemini = AIAccount(name: "Gemini", provider: .gemini, models: ["gemini-4-hydrogen-low"])
            precondition(f.workspace.handoffModels(for: gemini) == gemini.models)
            f.workspace.switchActiveModel(to: "model-two", availability: .available)
            try f.finishSourceTurn(status: "interrupted")
            precondition((f.started.last?["sandboxPolicy"] as? JSON)?["writableRoots"] as? [String] == scope.additionalPaths)
            precondition(f.started.last?["approvalPolicy"] as? String == "never")
            precondition(f.workspace.recovery.journal.records["thread"]?.automaticSandboxApproval == true)
            try f.prepareModelHandoff()
            local.projects[0].additionalPaths = []
            precondition(f.workspace.handoffModels(for: gemini).isEmpty)
            precondition(ProjectWriteScope(cwd: main.path, additionalPaths: [linked.appendingPathComponent("missing").path]) == nil)
        }
        do {
            let f = try RecoveryFixture(); defer { f.clean() }
            let main = f.root.appendingPathComponent("project")
            let linkedA = f.root.appendingPathComponent("a linked")
            let linkedZ = f.root.appendingPathComponent("z linked")
            for directory in [linkedA, linkedZ] {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            }
            let local = DesktopLocalData()
            let project = ProjectItem(name: "Persisted multi-root", path: main.path,
                                      additionalPaths: [linkedZ.path, linkedA.path + "/.", main.path, linkedZ.path])
            local.projects = [project]
            f.workspace.localDataRef = local
            f.workspace.refreshResolvedProjectContext(inspectGit: false)
            try f.prepare(automaticSandboxApproval: true)
            guard let savedScope = f.workspace.recovery.journal.records["thread"]?.projectWriteScope else {
                preconditionFailure("Multi-folder checkpoint has no write scope")
            }
            let expectedMain = ProjectWriteScope.canonicalPath(main.path)
            let expectedLinked = [linkedA, linkedZ].map { ProjectWriteScope.canonicalPath($0.path) }
            precondition(savedScope.cwd == expectedMain && savedScope.additionalPaths == expectedLinked)
            let restored = RecoveryJournal(url: f.root.appendingPathComponent("journal/checkpoints.json"))
            precondition(restored.loadError == nil)
            guard let checkpoint = restored.records["thread"], let restoredScope = checkpoint.projectWriteScope else {
                preconditionFailure("RecoveryJournal did not restore the multi-folder write scope")
            }
            precondition(restoredScope == savedScope)
            precondition(restoredScope.cwd == expectedMain && restoredScope.additionalPaths == expectedLinked)
            precondition(ProjectWriteScope.canonicalPath(checkpoint.cwd) == expectedMain)
            precondition(checkpoint.phase == "paused")
            precondition(checkpoint.automaticSandboxApproval == true)
        }
        do {
            let transcript = [
                Message(author: "Você", text: "Descreva o projeto Safira"),
                Message(author: "WisdAI", text: "Etapa 1 pronta", turnId: "source"),
                Message(author: "WisdAI", text: "feito", kind: .command, status: "concluído", turnId: "source", output: "resultado confirmado"),
                Message(author: "WisdAI", text: "análise interna", kind: .reasoning, turnId: "source")
            ]
            let prompt = Workspace.providerContinuationPrompt(original: "Pedido original", messages: transcript, sourceTurnID: "source")
            for expected in ["somente em leitura", "Pedido original", "projeto Safira", "Etapa 1 pronta", "resultado confirmado"] {
                precondition(prompt.contains(expected))
            }
            precondition(!prompt.contains("análise interna"))
            let writePrompt = Workspace.providerContinuationPrompt(original: "Pedido original", messages: transcript,
                                                                   sourceTurnID: "source", mode: 1)
            precondition(writePrompt.contains("diff atual") && writePrompt.contains("trabalho restante dentro das pastas autorizadas"))
            precondition(Workspace.isMissingCodexThread("no rollout found for thread id fixture"))
            precondition(!Workspace.isMissingCodexThread("account permission denied"))
        }
        do {
            let f = try RecoveryFixture(); defer { f.clean() }; try f.prepareModelHandoff()
            f.workspace.mode = 2
            f.workspace.prompt = "Rascunho do próximo pedido"
            precondition(!f.workspace.canSelectModel("model-two", availability: .exhausted))
            f.workspace.switchActiveModel(to: "model-two", availability: .available)
            precondition(f.requests.contains("turn/interrupt") && f.started.isEmpty)
            try f.finishSourceTurn(status: "interrupted")
            try f.finishSourceTurn(status: "interrupted")
            precondition(f.started.count == 1 && f.started[0]["model"] as? String == "model-two")
            precondition(f.started[0]["threadId"] as? String == "thread")
            precondition((f.started[0]["sandboxPolicy"] as? JSON)?["type"] as? String == "workspaceWrite")
            precondition(f.started[0]["approvalPolicy"] as? String == "on-request")
            let input = (f.started[0]["input"] as? [JSON])?.first?["text"] as? String
            precondition(input?.contains("Etapa 1 pronta: Prata-74") == true)
            precondition(f.workspace.messages.filter { $0.author == "Você" }.count == 1)
            precondition(f.workspace.prompt == "Rascunho do próximo pedido")
        }
        do {
            let f = try RecoveryFixture(); defer { f.clean() }; try f.prepareModelHandoff()
            f.workspace.switchActiveModel(to: "model-two", availability: .available)
            try f.finishSourceTurn(status: "completed")
            precondition(f.started.isEmpty && f.workspace.activeTasks["thread"] == nil)
        }
        do {
            let f = try RecoveryFixture(); defer { f.clean() }; try f.prepare(); f.fail(); try await f.settle()
            precondition(f.started.count == 1 && f.started[0]["model"] as? String == "model-two")
            let text = ((f.started[0]["input"] as! [JSON])[0]["text"] as! String)
            precondition(!text.contains("ORIGINAL TASK"))
            precondition(f.started[0]["effort"] == nil)
            precondition(f.workspace.recovery.journal.records["thread"]!.operations.first!.id == "completed-write")
            f.fail(turn: "original"); try await f.settle(); precondition(f.started.count == 1)
            let duplicate: JSON = ["method": "turn/completed", "params": ["threadId": "thread", "turn": ["id": "original", "status": "failed", "error": ["codexErrorInfo": "rateLimitExceeded", "message": "duplicate"]]]]
            f.workspace.receive(try JSONSerialization.data(withJSONObject: duplicate))
            precondition(f.workspace.activeTasks["thread"]?.turnId == "continued-1")
            let content = try String(contentsOf: f.root.appendingPathComponent("project/done.txt"), encoding: .utf8)
            precondition(content == "completed-once\n")
        }
        do {
            let f = try RecoveryFixture(); defer { f.clean() }; try f.prepare(); f.fail("usageLimitExceeded"); try await f.settle()
            precondition(f.active == "b" && f.started.count == 1 && f.started[0]["model"] as? String == "model-three")
            precondition(f.requests.contains("accountSession/switch"))
            precondition((f.started[0]["sandboxPolicy"] as! JSON)["type"] as? String == "workspaceWrite")
            precondition(f.started[0]["approvalPolicy"] as? String == "on-request")
        }
        do {
            let f = try RecoveryFixture(); defer { f.clean() }; try f.prepare(accepted: false); f.fail(turn: nil); try await f.settle()
            precondition((f.started[0]["input"] as! [JSON])[0]["text"] as? String == "ORIGINAL TASK MUST NOT BE REPLAYED")
        }
        do {
            let f = try RecoveryFixture(); defer { f.clean() }; try f.prepare(); f.unknownOperation = true; f.fail(); try await f.settle()
            precondition(f.started.isEmpty && f.workspace.recovery.journal.records["thread"]?.phase == "paused")
        }
        do {
            let f = try RecoveryFixture(); defer { f.clean() }; try f.prepare(); f.changeProjectOnResume = true; f.fail(); try await f.settle()
            precondition(f.started.isEmpty && f.workspace.recovery.journal.records["thread"]?.phase == "paused")
        }
        do {
            let f = try RecoveryFixture(); defer { f.clean() }; try f.prepare(); f.denySwitch = true; f.fail("usageLimitExceeded"); try await f.settle()
            precondition(f.started.isEmpty && f.workspace.recovery.journal.records["thread"]?.phase == "paused")
        }
        do {
            let f = try RecoveryFixture(); defer { f.clean() }; try f.prepare(); f.workspace.mode = 0; f.fail(); try await f.settle()
            precondition((f.started[0]["sandboxPolicy"] as! JSON)["type"] as? String == "readOnly")
        }
        do {
            let f = try RecoveryFixture(); defer { f.clean() }; try f.prepare(); f.sessions = ["a"]; f.fail("usageLimitExceeded"); try await f.settle()
            precondition(f.started.isEmpty && f.workspace.recovery.journal.records["thread"]?.phase == "waiting")
            f.workspace.recovery.tick(); try await f.settle(); precondition(f.started.isEmpty)
            let restored = RecoveryJournal(url: f.root.appendingPathComponent("journal/checkpoints.json"))
            precondition(restored.records["thread"]?.phase == "paused" && !restored.cooldowns.isEmpty)
        }
        do {
            let f = try RecoveryFixture(); defer { f.clean() }; try f.prepare(ephemeral: true)
            let restored = RecoveryJournal(url: f.root.appendingPathComponent("journal/checkpoints.json")); precondition(restored.records.isEmpty)
        }
        do {
            let f = try RecoveryFixture(); defer { f.clean() }; try f.prepare(); f.turnStatus = "completed"; f.fail(); try await f.settle()
            precondition(f.started.isEmpty && f.workspace.recovery.journal.records["thread"] == nil)
        }
        do {
            let f = try RecoveryFixture(); defer { f.clean() }; try f.prepare(); f.rejectNextStart = "usageLimitExceeded"; f.fail(); try await f.settle()
            precondition(f.started.count == 2 && f.active == "b")
        }
        do {
            let f = try RecoveryFixture(); defer { f.clean() }; try f.prepare(); f.sessions = ["a"]; f.fail("usageLimitExceeded"); try await f.settle()
            f.workspace.recovery.journal.cooldowns = []
            f.workspace.recovery.journal.records["thread"]?.retryAfter = Date().addingTimeInterval(-1)
            f.workspace.recovery.tick(); try await f.settle()
            precondition(f.started.count == 1) // Limits renewed; the preserved task can continue.
        }
        do {
            let f = try RecoveryFixture(); defer { f.clean() }; try f.prepare(); f.workspace.automaticFallback = false; f.fail(); try await f.settle()
            precondition(f.started.isEmpty && f.workspace.recovery.journal.records["thread"]?.phase == "paused")
        }
        do {
            let f = try RecoveryFixture(); defer { f.clean() }
            let broken = f.root.appendingPathComponent("broken.json")
            try Data("broken".utf8).write(to: broken)
            let journal = RecoveryJournal(url: broken)
            do { try journal.save(); preconditionFailure("Corrupt checkpoint was overwritten") } catch { }
            let preserved = try Data(contentsOf: broken); precondition(preserved == Data("broken".utf8))
        }
        do {
            let f = try RecoveryFixture(); defer { f.clean() }
            try FileManager.default.removeItem(at: f.root.appendingPathComponent("project/.git"))
            _ = try RecoveryWorkspace.digest(f.root.appendingPathComponent("project").path)
        }
        do {
            let f = try RecoveryFixture(); defer { f.clean() }; try f.prepare(accepted: false)
            f.activeTurn = "unexpected-new-turn"
            f.fail(turn: nil); try await f.settle()
            precondition(f.started.isEmpty && f.workspace.recovery.journal.records["thread"]?.phase == "paused")
        }
        do {
            let f = try RecoveryFixture(); defer { f.clean() }; try f.prepare(); f.fail(); f.workspace.recovery.cancel("thread"); try await f.settle()
            precondition(f.started.isEmpty && f.workspace.recovery.journal.records["thread"]?.phase == "paused")
        }
        do {
            let f = try RecoveryFixture(); defer { f.clean() }; try f.prepare()
            f.workspace.activeTasks["other"] = ActiveThreadTask(threadId: "other", prompt: "parallel task")
            f.fail("usageLimitExceeded"); try await f.settle(); precondition(f.started.isEmpty)
            f.workspace.activeTasks.removeValue(forKey: "other"); f.workspace.recovery.tick(); try await f.settle()
            precondition(f.started.count == 1 && f.active == "b")
        }
        print("PASS: strict limits; model/account fallback; same-thread context; accepted input not replayed; duplicate events; policy preservation; stale files; unknown operations; missing auth; cooldown; restart and ephemeral privacy")
    }
}
