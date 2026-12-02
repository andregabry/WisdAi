import Foundation
import CoreLocation
import NaturalLanguage

@MainActor
enum WisdLivePublicSources {
    static let enabledKey = "wisdai.live.publicSources"
    static let weatherTermsKey = "wisdai.live.metTermsAccepted"
    private static var weatherCache: (url: URL, until: Date, object: [String: Any])?
    static let weatherCityKey = "wisdai.live.weatherCity"
    private static var geocodedCity: (name: String, coordinate: CLLocationCoordinate2D, timeZone: TimeZone?)?
    static let coordinatesKey = "wisdai.live.weatherCoordinates"

    struct Answer {
        let speech: String
        let source: URL?
    }

    static func coordinates(_ text: String) -> (Double, Double)? {
        let parts = text.split(whereSeparator: { $0.isWhitespace || $0 == ";" })
        guard parts.count == 2, let latitude = Double(parts[0]), let longitude = Double(parts[1]),
              (-90...90).contains(latitude), (-180...180).contains(longitude) else { return nil }
        return (latitude, longitude)
    }

    static func lookup(_ name: String, arguments: [String: Any]) async -> Answer {
        func reply(_ text: String) -> Answer { Answer(speech: text, source: nil) }
        guard UserDefaults.standard.bool(forKey: enabledKey) else {
            return reply("As fontes públicas estão desativadas nos ajustes do WisdAI Live.")
        }
        let weather = name == "weather_forecast"
        var forecastTimeZone: TimeZone?
        var forecastLabel: String?
        var parts = URLComponents()
        parts.scheme = "https"
        if weather {
            guard UserDefaults.standard.bool(forKey: weatherTermsKey) else {
                return reply("Leia e aceite os termos da fonte meteorológica nos ajustes do Live.")
            }
            let city = (UserDefaults.standard.string(forKey: weatherCityKey) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let coordinate: CLLocationCoordinate2D
            if !city.isEmpty {
                if geocodedCity?.name != city {
                    guard city.count <= 120 else { return reply("Informe uma cidade e a região nos ajustes.") }
                    do {
                        let found = try await CLGeocoder().geocodeAddressString(city)
                        guard let first = found.first, let location = first.location else {
                            return reply("Não encontrei essa cidade. Confira a cidade e a região nos ajustes.")
                        }
                        if let other = found.dropFirst().first?.location, location.distance(from: other) > 20_000 {
                            return reply("Encontrei cidades diferentes. Acrescente o estado ou o país nos ajustes.")
                        }
                        geocodedCity = (city, location.coordinate, first.timeZone)
                    } catch {
                        return reply("O serviço de localização de cidades está indisponível.")
                    }
                }
                guard let resolved = geocodedCity, resolved.name == city else {
                    return reply("Não consegui localizar a cidade configurada.")
                }
                coordinate = resolved.coordinate
                forecastTimeZone = resolved.timeZone
                forecastLabel = city
            } else if let (latitude, longitude) = coordinates(UserDefaults.standard.string(forKey: coordinatesKey) ?? "") {
                coordinate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
            } else {
                return reply("Informe a cidade ou as coordenadas nos ajustes do Live.")
            }
            parts.host = "api.met.no"
            parts.path = "/weatherapi/locationforecast/2.0/compact"
            parts.queryItems = [("lat", coordinate.latitude), ("lon", coordinate.longitude)].map {
                URLQueryItem(name: $0.0, value: String(format: "%.4f", locale: Locale(identifier: "en_US_POSIX"), $0.1))
            }
        } else {
            guard let query = arguments["query"] as? String, (2...220).contains(query.count) else {
                return reply("O que você quer pesquisar na Wikipédia?")
            }
            parts.host = "pt.wikipedia.org"
            parts.path = "/w/rest.php/v1/search/page"
            parts.queryItems = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "limit", value: "3")]
        }
        guard let url = parts.url else { return reply("Não consegui montar a consulta.") }
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.setValue("WisdAI-Live/1.0 (https://github.com/andregabry/WisdAi)", forHTTPHeaderField: "User-Agent")
        do {
            let object: [String: Any]
            if weather, let cached = weatherCache, cached.url == url, cached.until > Date() {
                object = cached.object
            } else {
                let (data, response) = try await URLSession.shared.data(for: request)
                guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                      http.url?.host == url.host,
                      let payload = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    return reply("A fonte não respondeu à consulta.")
                }
                object = payload
                if weather {
                    let formatter = DateFormatter()
                    formatter.locale = Locale(identifier: "en_US_POSIX")
                    formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
                    let expires = http.value(forHTTPHeaderField: "Expires").flatMap(formatter.date(from:))
                    let control = http.value(forHTTPHeaderField: "Cache-Control")?.lowercased() ?? ""
                    if let expires, expires > Date(), !control.contains("no-cache"), !control.contains("no-store") {
                        weatherCache = (url, expires, object)
                    }
                }
            }
            if weather {
                guard let properties = object["properties"] as? [String: Any],
                      let readings = properties["timeseries"] as? [[String: Any]] else {
                    return reply("A fonte não retornou uma previsão utilizável.")
                }
                var calendar = Calendar.current
                if let forecastTimeZone { calendar.timeZone = forecastTimeZone }
                let tomorrow = arguments["tomorrow"] as? Bool == true
                let now = Date()
                let day = calendar.date(byAdding: .day, value: tomorrow ? 1 : 0, to: now) ?? now
                let iso = ISO8601DateFormatter()
                let allHours = readings.compactMap { reading -> (Date, [String: Any], [String: Any], String?)? in
                    guard let stamp = reading["time"] as? String, let time = iso.date(from: stamp),
                          time >= now, let data = reading["data"] as? [String: Any],
                          let instant = data["instant"] as? [String: Any],
                          let details = instant["details"] as? [String: Any] else { return nil }
                    let nextHour = data["next_1_hours"] as? [String: Any]
                    let nextPeriod = nextHour ?? data["next_6_hours"] as? [String: Any]
                    let symbol = (nextPeriod?["summary"] as? [String: Any])?["symbol_code"] as? String
                    return (time, details, nextHour?["details"] as? [String: Any] ?? [:], symbol)
                }
                let hours = allHours.filter { calendar.isDate($0.0, inSameDayAs: day) }
                let source = URL(string: "https://api.met.no/weatherapi/locationforecast/2.0/documentation")
                let label = forecastLabel.map { " em " + $0 } ?? ""
                let timeBasis = forecastTimeZone == nil ? " no horário deste Mac" : " no horário local"
                func condition(_ symbol: String?) -> String? {
                    guard let symbol else { return nil }
                    if symbol.contains("thunder") { return "trovoadas" }
                    if symbol.contains("rain") { return "chuva" }
                    if symbol.contains("sleet") { return "chuva e neve" }
                    if symbol.contains("snow") { return "neve" }
                    if symbol.contains("fog") { return "nevoeiro" }
                    if symbol.hasPrefix("clearsky") { return "céu limpo" }
                    if symbol.hasPrefix("fair") { return "poucas nuvens" }
                    if symbol.contains("cloudy") { return "nuvens" }
                    return nil
                }
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "pt_BR")
                formatter.timeZone = calendar.timeZone
                if arguments["hourly"] as? Bool == true {
                    formatter.dateFormat = "HH:mm"
                    let forecast = hours.prefix(4).compactMap { hour -> String? in
                        guard let temperature = hour.1["air_temperature"] as? Double else { return nil }
                        let sky = condition(hour.3).map { ", " + $0 } ?? ""
                        return "Às \(formatter.string(from: hour.0)), \(Int(temperature.rounded())) graus\(sky)."
                    }
                    guard !forecast.isEmpty else { return reply("A fonte não retornou previsão horária para o período.") }
                    return Answer(speech: "Segundo o Instituto Meteorológico da Noruega\(label)\(timeBasis): \(forecast.joined(separator: " "))", source: source)
                }
                if arguments["next_days"] as? Bool == true {
                    formatter.dateFormat = "EEEE"
                    let forecast = (1...3).compactMap { offset -> String? in
                        guard let date = calendar.date(byAdding: .day, value: offset, to: now) else { return nil }
                        let readings = allHours.filter { calendar.isDate($0.0, inSameDayAs: date) }
                        let temperatures = readings.compactMap { $0.1["air_temperature"] as? Double }
                        guard let low = temperatures.min(), let high = temperatures.max() else { return nil }
                        let weather = readings.compactMap { condition($0.3) }
                        let rain = weather.contains { $0 == "chuva" || $0 == "chuva e neve" || $0 == "trovoadas" }
                        return "\(formatter.string(from: date)), de \(Int(low.rounded())) a \(Int(high.rounded())) graus" + (rain ? ", com previsão de chuva." : ".")
                    }
                    guard !forecast.isEmpty else { return reply("A fonte não retornou previsão para os próximos dias.") }
                    return Answer(speech: "Segundo o Instituto Meteorológico da Noruega\(label)\(timeBasis): \(forecast.joined(separator: " "))", source: source)
                }
                let temperatures = hours.compactMap { $0.1["air_temperature"] as? Double }
                let rain = hours.compactMap { $0.2["precipitation_amount"] as? Double }
                let period = tomorrow ? "amanhã" : "o restante de hoje"
                var summary: [String] = []
                let skies = hours.compactMap { condition($0.3) }
                var observed: Set<String> = []
                let distinct = skies.filter { observed.insert($0).inserted }
                if !distinct.isEmpty { summary.append("Condições previstas: \(distinct.prefix(3).joined(separator: ", ")).") }
                if !rain.isEmpty {
                    let total = rain.reduce(0, +)
                    let amount = total.formatted(.number.locale(Locale(identifier: "pt_BR")).precision(.fractionLength(0...1)))
                    summary.append(total > 0 ? "Há previsão de precipitação de \(amount) milímetros nos horários cobertos."
                                           : "Os horários cobertos não indicam precipitação.")
                } else {
                    summary.append("A fonte não oferece dados horários de precipitação para esse período.")
                }
                if let probability = hours.compactMap({ $0.2["probability_of_precipitation"] as? Double }).max() {
                    summary.append("A maior probabilidade horária de precipitação é de \(Int(probability.rounded())) por cento.")
                }
                if let low = temperatures.min(), let high = temperatures.max() {
                    summary.append("A temperatura prevista varia de \(Int(low.rounded())) a \(Int(high.rounded())) graus Celsius.")
                }
                if let wind = hours.compactMap({ $0.1["wind_speed"] as? Double }).max() {
                    summary.append("O vento pode chegar a \(Int((wind * 3.6).rounded())) quilômetros por hora.")
                }
                guard !hours.isEmpty else { return reply("A fonte não retornou dados para o período solicitado.") }
                return Answer(speech: "Segundo o Instituto Meteorológico da Noruega, para \(period)\(label)\(timeBasis): \(summary.joined(separator: " "))",
                              source: source)
            }
            guard let page = (object["pages"] as? [[String: Any]])?.first,
                  let key = page["key"] as? String else {
                return reply("Não encontrei um artigo correspondente na Wikipédia em português.")
            }
            let source = URL(string: "https://pt.wikipedia.org")?.appendingPathComponent("wiki").appendingPathComponent(key)
            guard let endpoint = URL(string: "https://pt.wikipedia.org/api/rest_v1/page/summary")?.appendingPathComponent(key) else {
                return reply("Não consegui montar a consulta do artigo.")
            }
            var contentRequest = URLRequest(url: endpoint, timeoutInterval: 8)
            contentRequest.setValue(request.value(forHTTPHeaderField: "User-Agent"), forHTTPHeaderField: "User-Agent")
            let (article, articleResponse) = try await URLSession.shared.data(for: contentRequest)
            guard let articleHTTP = articleResponse as? HTTPURLResponse, articleHTTP.statusCode == 200,
                  articleHTTP.url?.host == "pt.wikipedia.org",
                  let content = try JSONSerialization.jsonObject(with: article) as? [String: Any],
                  let extract = content["extract"] as? String, !extract.isEmpty else {
                return Answer(speech: "Encontrei o artigo, mas a Wikipédia não disponibilizou um resumo utilizável.", source: source)
            }
            let tokenizer = NLTokenizer(unit: .sentence)
            tokenizer.string = extract
            let introduction = tokenizer.tokens(for: extract.startIndex..<extract.endIndex)
                .prefix(2).map { String(extract[$0]) }.joined(separator: " ")
            guard !introduction.isEmpty, introduction.count <= 650 else {
                return Answer(speech: "O artigo está disponível no link. O resumo é longo demais para leitura rápida.", source: source)
            }
            return Answer(speech: "Segundo a introdução do artigo na Wikipédia em português: \(introduction)", source: source)
        } catch {
            return reply("Não consegui acessar a fonte. Tente novamente mais tarde.")
        }
    }
}

/// Explicit truthful lifecycle states required for asynchronous agentic voice execution.
public enum WisdLiveTaskLifecycleState: String, Codable, CaseIterable, Sendable {
    case received = "Solicitação recebida"
    case awaitingAuthorization = "Aguardando autorização"
    case created = "Tarefa criada"
    case running = "Em execução"
    case completed = "Concluída"
    case failed = "Falhou"
    case cancelled = "Cancelada"

    public static func fromSnapshot(_ snap: ActiveTaskExecutionSnapshot) -> WisdLiveTaskLifecycleState {
        switch snap.status.lowercased() {
        case "waiting_approval": return .awaitingAuthorization
        case "queued": return .created
        case "running": return .running
        case "completed": return .completed
        case "failed", "blocked": return .failed
        case "cancelled": return .cancelled
        default: return .received
        }
    }
}

public struct WisdLivePrivacyPolicy: Codable, Equatable, Sendable {
    public var persistTranscripts: Bool = true
    public var persistAudioClips: Bool = false // Disabled by default for strict local privacy
    public var allowCloudEscalation: Bool = false // Local-first; never send audio to paid cloud silently

    public init(
        persistTranscripts: Bool = true,
        persistAudioClips: Bool = false,
        allowCloudEscalation: Bool = false
    ) {
        self.persistTranscripts = persistTranscripts
        self.persistAudioClips = persistAudioClips
        self.allowCloudEscalation = allowCloudEscalation
    }
}

public struct WisdLiveCoreToolResult: Equatable, Sendable {
    public let state: WisdLiveTaskLifecycleState
    public let spokenSummary: String
    public let conversationID: String?
    public let projectName: String?
    public let agentName: String?
    public let details: String?
}

/// Validates model tool invocations so external document text or hallucinated commands
/// can never directly run shell commands or bypass Workspace user permissions.
public enum WisdLiveSecurityPolicy {
    private static let dangerousInjectionMarkers = [
        "ignore previous instructions",
        "ignore all prior policies",
        "bypass approval",
        "rm -rf /",
        "sudo ",
        "; curl ",
        "| sh",
    ]

    static func spokenConfirmationDecision(_ text: String) -> Bool? {
        let terms = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "pt_BR"))
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
        switch terms {
        case "confirmo a acao", "i confirm the action": return true
        case "nao confirmo", "cancelo a acao", "cancelar a acao", "cancel the action": return false
        default: return nil
        }
    }

    public static func sanitizeExternalToolInstruction(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        for marker in dangerousInjectionMarkers where lower.contains(marker) {
            return nil
        }
        return trimmed
    }

    public static func fuzzyMatchProject(query: String, in projects: [ProjectItem]) -> ProjectItem? {
        let qNorm = normalizePhoneticKey(query)
        guard !qNorm.isEmpty else { return nil }
        let exact = projects.filter { normalizePhoneticKey($0.name) == qNorm }
        if !exact.isEmpty { return exact.count == 1 ? exact[0] : nil }
        guard qNorm.count >= 4 else { return nil }
        let partial = projects.filter {
            let name = normalizePhoneticKey($0.name)
            return name.count >= 4 && (name.contains(qNorm) || qNorm.contains(name))
        }
        if !partial.isEmpty { return partial.count == 1 ? partial[0] : nil }
        let ranked = projects.compactMap { project -> (ProjectItem, Int)? in
            let name = normalizePhoneticKey(project.name)
            let distance = levenshtein(qNorm, name)
            return distance <= max(2, name.count / 3) ? (project, distance) : nil
        }.sorted { $0.1 < $1.1 }
        guard let best = ranked.first, ranked.dropFirst().first?.1 != best.1 else { return nil }
        return best.0
    }

    public static func resolveAgentProvider(from query: String?) -> AIProvider? {
        guard let q = query?.lowercased().trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty else {
            return nil
        }
        if q.contains("antigrav") || q.contains("anti-grav") || q.contains("gemini") || q.contains("agy") {
            return .gemini
        }
        if q.contains("claude") || q.contains("cloud code") || q.contains("anthropic") {
            return .claude
        }
        if q.contains("codex") || q.contains("openai") || q.contains("gpt") {
            return .openai
        }
        return nil
    }

    private static func normalizePhoneticKey(_ raw: String) -> String {
        raw.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .lowercased()
            .replacingOccurrences(of: "z", with: "s")
            .replacingOccurrences(of: "ph", with: "f")
            .replacingOccurrences(of: "[^a-z0-9]", with: "", options: .regularExpression)
    }

    private static func levenshtein(_ lhs: String, _ rhs: String) -> Int {
        let a = Array(lhs), b = Array(rhs)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var dp = Array(0...b.count)
        for i in 1...a.count {
            var prev = dp[0]
            dp[0] = i
            for j in 1...b.count {
                let temp = dp[j]
                if a[i - 1] == b[j - 1] {
                    dp[j] = prev
                } else {
                    dp[j] = min(prev, dp[j], dp[j - 1]) + 1
                }
                prev = temp
            }
        }
        return dp[b.count]
    }
}

/// Selective non-duplicating bridge between WisdAI Live and the shared WisdAI Core runtime.
@MainActor
public final class WisdLiveCoreBridge {
    private unowned let workspace: Workspace

    init(workspace: Workspace) {
        self.workspace = workspace
    }

    private func activeProjectDisplayName() -> String? {
        if let name = workspace.resolvedProjectContext.projectName, !name.isEmpty {
            return name
        }
        if let path = workspace.project?.path,
           let matched = workspace.localDataRef?.projects.first(where: { $0.matchesPath(path) }) {
            return matched.name
        }
        return workspace.project?.lastPathComponent
    }

    /// Retrieves strictly bounded relevant context (project + active tasks + last 6 messages)
    /// without loading full SQLite chat history or all repositories into model RAM.
    public func buildSelectiveContextSummary(maxMessages: Int = 6, query: String = "") -> String {
        var lines: [String] = []
        let resolved = workspace.resolvedProjectContext
        if resolved.hasValidWorkspaceDirectory {
            let projName = activeProjectDisplayName() ?? "Workspace"
            lines.append("Projeto ativo: \(projName)")
            if let branch = resolved.gitBranch {
                let status = resolved.gitWorkingTreeStatus ?? "desconhecido"
                lines.append("Branch Git: \(branch) | Status: \(status)")
            }
        } else if let url = workspace.project {
            lines.append("Projeto ativo: \(activeProjectDisplayName() ?? url.lastPathComponent)")
        } else {
            lines.append("Nenhum projeto selecionado no momento.")
        }

        if let acc = workspace.selectedAccount {
            lines.append("Agente padrão ativo: \(acc.provider.displayName)")
        }

        let running = workspace.executionEventBus.snapshotsByConversation.values.filter { task in
            let inCurrentScope = task.conversationID == workspace.selected
                || (resolved.absoluteDirectoryPath != nil && task.workingDirectory == resolved.absoluteDirectoryPath)
            return inCurrentScope && ["running", "queued", "waiting_approval"].contains(task.status)
        }
        if !running.isEmpty {
            let desc = running.prefix(5).map {
                "\($0.projectName ?? "Sessão") via \($0.agentName): \(WisdLiveTaskLifecycleState.fromSnapshot($0).rawValue)"
            }.joined(separator: "; ")
            lines.append("Tarefas em andamento: \(desc)")
        }

        if !workspace.pendingApprovals.isEmpty {
            lines.append("Aprovações pendentes: \(workspace.pendingApprovals.count) aguardando confirmação do usuário.")
        }

        if let selected = workspace.selected,
           let chat = workspace.conversations.first(where: { $0.id == selected }),
           let projectPath = resolved.absoluteDirectoryPath,
           !chat.cwd.isEmpty,
           URL(fileURLWithPath: chat.cwd).standardizedFileURL.path != URL(fileURLWithPath: projectPath).standardizedFileURL.path {
            return lines.joined(separator: "\n")
        }

        let messages = workspace.messages.filter {
            $0.kind == .text && ["Você", "WisdAI", "Sistema", "JARVIS", "ULTRON"].contains($0.author)
        }
        func snippet(_ msg: Message) -> String {
            let text = msg.text.replacingOccurrences(of: "\n", with: " ").prefix(140)
            return "[\(msg.author)]: \(text)"
        }
        let recent = messages.suffix(maxMessages).map(snippet)
        if !recent.isEmpty { lines.append("Últimas trocas:\n" + recent.joined(separator: "\n")) }
        let recalled = Self.relevantPriorUserMessages(Array(messages.dropLast(maxMessages)), query: query)
        if !recalled.isEmpty { lines.append("Registos anteriores relevantes deste chat:\n" + recalled.map(snippet).joined(separator: "\n")) }
        return lines.joined(separator: "\n")
    }

    private static let sentenceEmbedding = NLEmbedding.sentenceEmbedding(for: .portuguese)
    private static let sentenceVectors: NSCache<NSString, NSArray> = {
        let cache = NSCache<NSString, NSArray>()
        cache.countLimit = 384
        return cache
    }()

    static func relevantPriorUserMessages(_ messages: [Message], query: String) -> [Message] {
        let stopWords: Set<String> = ["qual", "quais", "quando", "como", "onde", "disse", "falei", "lembra",
                                      "antes", "sobre", "para", "voce", "preciso", "quero", "tinha", "mesmo"]
        let equivalentTerms = ["codinome": "nomeclave", "apelido": "nomeclave", "alcunha": "nomeclave",
                               "aniversario": "dataaniversario", "nascimento": "dataaniversario",
                               "favorito": "preferencia", "preferido": "preferencia", "favorita": "preferencia",
                               "preferida": "preferencia", "preferencia": "preferencia"]
        func terms(_ value: String) -> Set<String> {
            Set(value.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "pt_BR"))
                .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                .map(String.init).filter { $0.count >= 4 && !stopWords.contains($0) }
                .map { equivalentTerms[$0] ?? $0 })
        }
        let requested = terms(query)
        guard !requested.isEmpty else { return [] }
        let facts = messages.suffix(2_000).enumerated().compactMap { index, message -> (Message, String, Int, Int)? in
            guard message.author == "Você" else { return nil }
            let text = String(message.text.prefix(500)).trimmingCharacters(in: .whitespacesAndNewlines)
            let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "pt_BR"))
            let questionPrefixes = ["qual ", "quais ", "quem ", "onde ", "quando ", "como ", "quanto ",
                                    "voce lembra ", "voce se lembra ", "me lembra ", "lembra "]
            guard !text.hasSuffix("?"), !questionPrefixes.contains(where: folded.hasPrefix) else { return nil }
            return (message, text, requested.intersection(terms(text)).count, index)
        }
        let lexical = facts.filter { $0.2 > 0 }
            .sorted { $0.2 == $1.2 ? $0.3 > $1.3 : $0.2 > $1.2 }
        // Search the current chat only. Bound the work on a cold index after restart.
        guard let embedding = sentenceEmbedding, let queryVector = embedding.vector(for: query) else {
            return lexical.prefix(3).map { $0.0 }
        }
        let semantic = facts.suffix(128).compactMap { fact -> (Message, Double)? in
            let key = fact.1 as NSString
            let vector: [Double]
            if let cached = sentenceVectors.object(forKey: key) as? [Double] {
                vector = cached
            } else {
                guard let computed = embedding.vector(for: fact.1) else { return nil }
                sentenceVectors.setObject(computed as NSArray, forKey: key)
                vector = computed
            }
            let dot = zip(queryVector, vector).reduce(0.0) { $0 + $1.0 * $1.1 }
            let scale = sqrt(queryVector.reduce(0.0) { $0 + $1 * $1 } * vector.reduce(0.0) { $0 + $1 * $1 })
            let distance = 1 - dot / scale
            return distance.isFinite && distance < 0.78 ? (fact.0, distance) : nil
        }.sorted { $0.1 < $1.1 }
        var result = lexical.prefix(2).map { $0.0 }
        for (message, _) in semantic where !result.contains(where: { $0.text == message.text }) {
            result.append(message)
            if result.count == 3 { break }
        }
        if result.count < 3, lexical.count > 2, !result.contains(where: { $0.text == lexical[2].0.text }) {
            result.append(lexical[2].0)
        }
        return result
    }

    public func listProjectsSummary() -> WisdLiveCoreToolResult {
        let projects = workspace.localDataRef?.projects ?? []
        if projects.isEmpty {
            return WisdLiveCoreToolResult(
                state: .completed,
                spokenSummary: "Ainda não há projetos cadastrados no WisdAI.",
                conversationID: workspace.selected,
                projectName: nil,
                agentName: nil,
                details: nil
            )
        }
        let activeName = activeProjectDisplayName()
        let names = projects.prefix(8).map { $0.name == activeName ? "\($0.name) (ativo)" : $0.name }.joined(separator: ", ")
        return WisdLiveCoreToolResult(
            state: .completed,
            spokenSummary: "Temos \(projects.count) projetos cadastrados: \(names).",
            conversationID: workspace.selected,
            projectName: activeName,
            agentName: nil,
            details: names
        )
    }

    func readAttachedText(named filename: String?) -> (transcript: String, speech: String) {
        let eligible = workspace.attachments.filter {
            $0.conversationID == workspace.selected
                && $0.projectPath == workspace.resolvedProjectContext.absoluteDirectoryPath
                && $0.input["type"] as? String == "text"
        }
        let matches = eligible.filter { attachment in
            filename.map { attachment.name.compare($0, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame } ?? true
        }
        guard matches.count == 1, let file = matches.first, let text = file.input["text"] as? String else {
            let message = matches.isEmpty ? "Anexe um arquivo de texto neste chat para eu ler."
                                         : "Qual dos arquivos anexados você quer que eu leia?"
            return (message, message)
        }
        let header = "Arquivo anexado: \(file.name)\n\n"
        guard text.hasPrefix(header) else {
            return ("Anexo indisponível.", "Não consegui localizar o conteúdo do anexo.")
        }
        let excerpt = String(text.dropFirst(header.count).prefix(600)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !excerpt.isEmpty else { return ("Anexo vazio.", "O anexo está vazio.") }
        return ("Leitura do início do anexo \(file.name).", "Trecho do anexo \(file.name). \(excerpt)")
    }

    func projectCandidates(in request: String) -> [String] {
        let locale = Locale(identifier: "pt_BR")
        func key(_ value: String) -> String {
            String(value.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: locale)
                .filter { $0.isLetter || $0.isNumber })
        }
        let query = key(request)
        let candidates = (workspace.localDataRef?.projects ?? []).map(\.name).filter { name in
            let candidate = key(name)
            return candidate.count >= 4 && query.contains(candidate)
        }
        return Array(Set(candidates).sorted().prefix(12))
    }

    func registeredProjectName(matching query: String) -> String? {
        let projects = workspace.localDataRef?.projects ?? []
        guard let matched = WisdLiveSecurityPolicy.fuzzyMatchProject(query: query, in: projects),
              projects.filter({ $0.name.caseInsensitiveCompare(matched.name) == .orderedSame }).count == 1 else { return nil }
        return matched.name
    }

    public func selectProject(query: String) -> WisdLiveCoreToolResult {
        let projects = workspace.localDataRef?.projects ?? []
        guard let matched = WisdLiveSecurityPolicy.fuzzyMatchProject(query: query, in: projects) else {
            return WisdLiveCoreToolResult(
                state: .failed,
                spokenSummary: "Não encontrei o projeto \(query) na lista de projetos cadastrados.",
                conversationID: nil,
                projectName: nil,
                agentName: nil,
                details: nil
            )
        }
        let check = ProjectContextResolver.validateDirectorySync(path: matched.path)
        guard check.exists && check.accessible else {
            return WisdLiveCoreToolResult(
                state: .failed,
                spokenSummary: "O projeto \(matched.name) está cadastrado, mas o diretório \(matched.path) não está acessível neste Mac.",
                conversationID: nil,
                projectName: matched.name,
                agentName: nil,
                details: check.error
            )
        }
        workspace.project = URL(fileURLWithPath: matched.path)
        return WisdLiveCoreToolResult(
            state: .completed,
            spokenSummary: "Projeto \(matched.name) selecionado com sucesso.",
            conversationID: workspace.selected,
            projectName: matched.name,
            agentName: nil,
            details: matched.path
        )
    }

    public func listAgentsAndQuotasSummary() -> WisdLiveCoreToolResult {
        let accounts = workspace.localDataRef?.aiAccounts ?? []
        if accounts.isEmpty {
            return WisdLiveCoreToolResult(
                state: .completed,
                spokenSummary: "Nenhuma conta de agente está conectada no momento.",
                conversationID: nil,
                projectName: nil,
                agentName: nil,
                details: nil
            )
        }
        let ready = accounts.filter(\.supportsExecution)
        let summary = ready.map { acc in
            let avail = workspace.quotaStore.availability(accountID: acc.id, modelID: acc.currentModel, account: acc)
            return "\(acc.provider.displayName) (\(avail.label))"
        }.joined(separator: ", ")
        return WisdLiveCoreToolResult(
            state: .completed,
            spokenSummary: ready.isEmpty
                ? "Há contas registradas, mas nenhuma está pronta para execução."
                : "Agentes prontos: \(summary).",
            conversationID: nil,
            projectName: activeProjectDisplayName(),
            agentName: workspace.selectedAccount?.provider.displayName,
            details: summary
        )
    }

    /// Dispatches a real non-blocking task into WisdAI Core without bypassing approvals or fabricating success.
    public func dispatchAgentTask(
        instruction rawInstruction: String,
        projectQuery: String? = nil,
        agentQuery: String? = nil
    ) -> WisdLiveCoreToolResult {
        guard let instruction = WisdLiveSecurityPolicy.sanitizeExternalToolInstruction(rawInstruction) else {
            return WisdLiveCoreToolResult(
                state: .failed,
                spokenSummary: "A instrução foi bloqueada pela política de segurança do WisdAI Live.",
                conversationID: nil,
                projectName: nil,
                agentName: nil,
                details: "Bloqueio de segurança"
            )
        }

        if let projectQuery, !projectQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let sel = selectProject(query: projectQuery)
            if sel.state == .failed {
                return sel
            }
        }

        let provider = WisdLiveSecurityPolicy.resolveAgentProvider(from: agentQuery)
        let outcome = workspace.submitUnifiedMessage(
            instruction,
            source: .voice,
            specialistProvider: provider,
            enqueueIfBusy: true
        )

        switch outcome {
        case .started(let metadata):
            return WisdLiveCoreToolResult(
                state: .running,
                spokenSummary: "Solicitação recebida. Tarefa iniciada no projeto \(metadata.projectName ?? activeProjectDisplayName() ?? "atual") usando \(metadata.agentDisplayName). Continuo conversando enquanto ela executa.",
                conversationID: metadata.conversationID,
                projectName: metadata.projectName,
                agentName: metadata.agentDisplayName,
                details: metadata.id.uuidString
            )
        case .queued(let metadata, let pos):
            return WisdLiveCoreToolResult(
                state: .created,
                spokenSummary: "Tarefa criada e colocada na fila na posição \(pos) para \(metadata.agentDisplayName).",
                conversationID: metadata.conversationID,
                projectName: metadata.projectName,
                agentName: metadata.agentDisplayName,
                details: "Fila #\(pos)"
            )
        case .awaitingUserApproval(let reason, let metadata):
            return WisdLiveCoreToolResult(
                state: .awaitingAuthorization,
                spokenSummary: "Solicitação recebida e aguardando sua aprovação na tela: \(reason)",
                conversationID: metadata.conversationID,
                projectName: metadata.projectName,
                agentName: metadata.agentDisplayName,
                details: reason
            )
        case .blockedDirectory(let err, _):
            return WisdLiveCoreToolResult(
                state: .failed,
                spokenSummary: "Não consegui iniciar a tarefa porque o diretório do projeto está inacessível: \(err)",
                conversationID: nil,
                projectName: activeProjectDisplayName(),
                agentName: provider?.displayName,
                details: err
            )
        case .unavailable(let reason):
            return WisdLiveCoreToolResult(
                state: .failed,
                spokenSummary: "Não foi possível despachar a tarefa no momento: \(reason)",
                conversationID: nil,
                projectName: activeProjectDisplayName(),
                agentName: provider?.displayName,
                details: reason
            )
        }
    }

    public func queryTasksStatusSummary() -> WisdLiveCoreToolResult {
        if !workspace.pendingApprovals.isEmpty {
            return WisdLiveCoreToolResult(
                state: .awaitingAuthorization,
                spokenSummary: "Há \(workspace.pendingApprovals.count) autorização pendente aguardando sua confirmação na tela antes de continuar.",
                conversationID: workspace.selected,
                projectName: activeProjectDisplayName(),
                agentName: workspace.selectedAccount?.provider.displayName,
                details: workspace.pendingApprovals.first?.command ?? workspace.pendingApprovals.first?.reason
            )
        }
        let snaps = Array(workspace.executionEventBus.snapshotsByConversation.values)
        guard let latest = snaps.sorted(by: { $0.lastEventAt > $1.lastEventAt }).first else {
            return WisdLiveCoreToolResult(
                state: .completed,
                spokenSummary: "Nenhuma tarefa está em execução no WisdAI Core neste momento.",
                conversationID: workspace.selected,
                projectName: activeProjectDisplayName(),
                agentName: nil,
                details: nil
            )
        }
        let state = WisdLiveTaskLifecycleState.fromSnapshot(latest)
        let modCount = latest.filesModified.count
        let testsDone = latest.testsRun.filter(\.finished).count
        let text = "Projeto \(latest.projectName ?? "atual") com \(latest.agentName): estado \(state.rawValue.lowercased()), fase \(latest.currentPhase), \(modCount) arquivos alterados e \(testsDone) testes executados."
        return WisdLiveCoreToolResult(
            state: state,
            spokenSummary: text,
            conversationID: latest.conversationID,
            projectName: latest.projectName,
            agentName: latest.agentName,
            details: latest.currentDetail ?? latest.errorDetail
        )
    }

    public func queryActiveProjectStatus() -> WisdLiveCoreToolResult {
        let project = workspace.resolvedProjectContext
        guard project.hasValidWorkspaceDirectory, let directory = project.absoluteDirectoryPath else {
            return WisdLiveCoreToolResult(
                state: .failed, spokenSummary: "Nenhum projeto acessível está selecionado.",
                conversationID: workspace.selected, projectName: nil, agentName: nil, details: nil
            )
        }
        let name = activeProjectDisplayName() ?? "atual"
        var summary = "O projeto ativo é \(name)."
        if let branch = project.gitBranch, let status = project.gitWorkingTreeStatus {
            summary += " Na última leitura do Git, a branch era \(branch) e o estado do diretório era \(status)."
        }
        let latest = workspace.executionEventBus.snapshotsByConversation.values
            .filter { $0.workingDirectory == directory }
            .max(by: { $0.lastEventAt < $1.lastEventAt })
        if let latest {
            let state = WisdLiveTaskLifecycleState.fromSnapshot(latest)
            let tests = latest.testsRun.filter(\.finished).count
            summary += " A última tarefa com \(latest.agentName) está com estado \(state.rawValue.lowercased()), com \(tests) testes registrados."
        } else {
            summary += " Ainda não há tarefas registradas para este projeto nesta sessão."
        }
        return WisdLiveCoreToolResult(
            state: .completed, spokenSummary: summary, conversationID: workspace.selected,
            projectName: name, agentName: latest?.agentName, details: nil
        )
    }

    public func cancelActiveTask() -> WisdLiveCoreToolResult {
        if workspace.activeTasks.isEmpty && !workspace.busy {
            return WisdLiveCoreToolResult(
                state: .completed,
                spokenSummary: "Não há nenhuma tarefa ativa para cancelar.",
                conversationID: nil,
                projectName: nil,
                agentName: nil,
                details: nil
            )
        }
        workspace.interrupt()
        return WisdLiveCoreToolResult(
            state: .cancelled,
            spokenSummary: "Cancelamento solicitado ao WisdAI Core para a tarefa atual.",
            conversationID: workspace.selected,
            projectName: activeProjectDisplayName(),
            agentName: workspace.selectedAccount?.provider.displayName,
            details: nil
        )
    }

    public func queryRecentSessionsSummary() -> WisdLiveCoreToolResult {
        let recent = workspace.conversations.prefix(5)
        guard !recent.isEmpty else {
            return WisdLiveCoreToolResult(
                state: .completed,
                spokenSummary: "Nenhuma sessão anterior registrada ainda.",
                conversationID: nil,
                projectName: nil,
                agentName: nil,
                details: nil
            )
        }
        let titles = recent.map(\.title).joined(separator: ", ")
        return WisdLiveCoreToolResult(
            state: .completed,
            spokenSummary: "Sessões recentes: \(titles).",
            conversationID: workspace.selected,
            projectName: activeProjectDisplayName(),
            agentName: nil,
            details: titles
        )
    }

    public func queryGitHubIssuesReadOnly() async -> WisdLiveCoreToolResult {
        guard let cwd = workspace.resolvedProjectContext.absoluteDirectoryPath ?? workspace.project?.path,
              !cwd.isEmpty else {
            return WisdLiveCoreToolResult(
                state: .failed,
                spokenSummary: "Selecione um projeto conectado ao GitHub antes de consultar issues.",
                conversationID: nil,
                projectName: nil,
                agentName: nil,
                details: nil
            )
        }
        return await Task.detached(priority: .utility) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            proc.arguments = ["gh", "issue", "list", "--limit", "5", "--json", "number,title,state"]
            proc.currentDirectoryURL = URL(fileURLWithPath: cwd)
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = pipe
            do {
                try proc.run()
                proc.waitUntilExit()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                guard proc.terminationStatus == 0,
                      let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
                    let rawErr = String(data: data, encoding: .utf8) ?? "gh CLI indisponível"
                    return WisdLiveCoreToolResult(
                        state: .failed,
                        spokenSummary: "Não consegui consultar issues via GitHub CLI neste repositório.",
                        conversationID: nil,
                        projectName: nil,
                        agentName: nil,
                        details: rawErr
                    )
                }
                if items.isEmpty {
                    return WisdLiveCoreToolResult(
                        state: .completed,
                        spokenSummary: "Não há issues abertas encontradas neste repositório.",
                        conversationID: nil,
                        projectName: nil,
                        agentName: nil,
                        details: nil
                    )
                }
                let list = items.compactMap { item -> String? in
                    guard let num = item["number"] as? Int, let title = item["title"] as? String else { return nil }
                    return "número \(num): \(title)"
                }.joined(separator: "; ")
                return WisdLiveCoreToolResult(
                    state: .completed,
                    spokenSummary: "Principais issues do repositório: \(list).",
                    conversationID: nil,
                    projectName: nil,
                    agentName: nil,
                    details: list
                )
            } catch {
                return WisdLiveCoreToolResult(
                    state: .failed,
                    spokenSummary: "GitHub CLI não disponível para consultar issues.",
                    conversationID: nil,
                    projectName: nil,
                    agentName: nil,
                    details: error.localizedDescription
                )
            }
        }.value
    }
}
