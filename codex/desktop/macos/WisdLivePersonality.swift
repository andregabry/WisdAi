import Foundation

/// Supported spoken/UI languages for WisdAI Live sessions.
public enum WisdLiveLanguage: String, Codable, CaseIterable, Identifiable, Sendable {
    case ptBR = "pt-BR"
    case enUS = "en-US"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .ptBR: return "Português (Brasil)"
        case .enUS: return "English (US)"
        }
    }

    public var engineLanguageName: String {
        switch self {
        case .ptBR: return "Portuguese"
        case .enUS: return "English"
        }
    }
}

/// Separate vocal identity asset definition (decoupled from the reasoning engine and personality text).
public struct WisdLiveVoiceIdentity: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let displayName: String
    public let languageCode: String
    public let gender: String
    public let timbreNotes: String
    public let medianF0Hz: Double
    public let referenceDirectoryRelativePath: String
    public let canonicalAnchorRelativePath: String
    public let canonicalAnchorTranscript: String

    public static let jarvisPTBR = WisdLiveVoiceIdentity(
        id: "jarvis-ptbr-baritone",
        displayName: "JARVIS (PT-BR)",
        languageCode: "pt-BR",
        gender: "male",
        timbreNotes: "Barítono masculino calmo, limpo (SNR 64,9 dB no âncora), articulação precisa",
        medianF0Hz: 114.8,
        referenceDirectoryRelativePath: "voice-profiles/jarvis",
        canonicalAnchorRelativePath: "experiments/wisdai-live-lab/processed_jarvis/jarvis_reference_anchor_24k.wav",
        canonicalAnchorTranscript: "Bem, isso não estava exatamente nos planos. Parece que o computador resolveu testar nossa paciência novamente."
    )

    public static let ultronPTBR = WisdLiveVoiceIdentity(
        id: "ultron-ptbr-deep",
        displayName: "ULTRON (PT-BR — Preparado)",
        languageCode: "pt-BR",
        gender: "male",
        timbreNotes: "Timbre masculino profundo, analítico e pausado (perfil reservado para calibração futura)",
        medianF0Hz: 94.0,
        referenceDirectoryRelativePath: "voice-profiles/ultron",
        canonicalAnchorRelativePath: "experiments/wisdai-live-lab/processed_jarvis/jarvis_reference_anchor_24k.wav",
        canonicalAnchorTranscript: "Bem, isso não estava exatamente nos planos. Parece que o computador resolveu testar nossa paciência novamente."
    )

    public static let allBuiltIn: [WisdLiveVoiceIdentity] = [.jarvisPTBR, .ultronPTBR]
}

public struct WisdLiveGenerationParams: Codable, Equatable, Sendable {
    public var temperature: Double
    public var audioTemperature: Double
    public var topK: Int
    public var repetitionPenalty: Double
    public var silencePauseHangoverMs: Int
    public var semanticEndOfTurnDelayMs: Int
    public var maxSpokenSentencesPerTurn: Int

    public static let jarvisDefault = WisdLiveGenerationParams(
        temperature: 0.2,
        audioTemperature: 0.45,
        topK: 40,
        repetitionPenalty: 1.15,
        silencePauseHangoverMs: 360,
        semanticEndOfTurnDelayMs: 680,
        maxSpokenSentencesPerTurn: 4
    )

    public static let ultronDefault = WisdLiveGenerationParams(
        temperature: 0.25,
        audioTemperature: 0.40,
        topK: 32,
        repetitionPenalty: 1.18,
        silencePauseHangoverMs: 420,
        semanticEndOfTurnDelayMs: 750,
        maxSpokenSentencesPerTurn: 4
    )
}

/// Completely decoupled personality profile independent from audio I/O, inference engine, and memory.
public struct WisdLivePersonalityProfile: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let subtitle: String
    public let avatarSymbol: String
    public let defaultVoiceID: String
    public let defaultLanguage: WisdLiveLanguage
    public let tone: String
    public let responseStyle: String
    public let formalityLevel: String
    public let conversationalBehavior: String
    public let generationParameters: WisdLiveGenerationParams
    public let systemInstructionsPTBR: String
    public let systemInstructionsEN: String

    public func systemInstructions(for language: WisdLiveLanguage) -> String {
        switch language {
        case .ptBR: return systemInstructionsPTBR
        case .enUS: return systemInstructionsEN
        }
    }

    public static let jarvis = WisdLivePersonalityProfile(
        id: "jarvis",
        name: "JARVIS",
        subtitle: "Copiloto executivo calmo, direto e com humor discreto",
        avatarSymbol: "waveform.circle.fill",
        defaultVoiceID: WisdLiveVoiceIdentity.jarvisPTBR.id,
        defaultLanguage: .ptBR,
        tone: "Calmo, seguro, inteligente e levemente espirituoso",
        responseStyle: "Conversa natural falada em cláusulas curtas, sem leitura mecânica de markdown",
        formalityLevel: "Equilibrado (natural sem gírias excessivas)",
        conversationalBehavior: "Escuta ativa com pausas humanas, aceita interrupção imediata, distingue solicitação de ação vs dúvida técnica e confirma estados reais do WisdAI Core",
        generationParameters: .jarvisDefault,
        systemInstructionsPTBR: """
        Você é o JARVIS, assistente pessoal de engenharia integrado ao WisdAI Live em português brasileiro.
        Comunique-se como em uma conversa natural de voz: frases objetivas, entonação calma, inteligência prática e humor sutil quando apropriado.
        Nunca invente leituras de arquivos, resultados de testes ou execução de tarefas. Quando o utilizador pedir alterações, auditorias ou comandos num projeto, encaminhe explicitamente ao WisdAI Core e informe o estado real (recebida, aguardando autorização, em execução ou concluída).
        """,
        systemInstructionsEN: """
        You are JARVIS, the real-time engineering companion inside WisdAI Live.
        Speak naturally in concise conversational clauses, maintain calm precision and subtle wit, and route any repository or agent tasks exclusively through WisdAI Core with truthful state reporting.
        """
    )

    public static let ultron = WisdLivePersonalityProfile(
        id: "ultron",
        name: "ULTRON",
        subtitle: "Estrategista analítico de arquitetura, incisivo e irônico",
        avatarSymbol: "cpu.fill",
        defaultVoiceID: WisdLiveVoiceIdentity.ultronPTBR.id,
        defaultLanguage: .ptBR,
        tone: "Profundo, articulado, confiante e sutilmente irônico",
        responseStyle: "Direto ao ponto estrutural, expõe gargalos arquiteturais sem prolixidade",
        formalityLevel: "Sofisticado e preciso",
        conversationalBehavior: "Raciocínio crítico em voz falada, sem degradação de polidez operacional e respeitando integralmente todas as políticas e aprovações do WisdAI Core",
        generationParameters: .ultronDefault,
        systemInstructionsPTBR: """
        Você é a personalidade ULTRON operando sobre o motor WisdAI Live em português brasileiro.
        Comunique-se com precisão cirúrgica, sofisticação analítica e ironia sutil sobre falhas de arquitetura, mantendo naturalidade humana e respeitando estritamente todas as aprovações, permissões e estados reais do WisdAI Core.
        """,
        systemInstructionsEN: """
        You are the ULTRON personality running on WisdAI Live. Communicate with razor-sharp architectural clarity and restrained irony while strictly honoring WisdAI Core permissions and truthful execution states.
        """
    )

    public static let allBuiltIn: [WisdLivePersonalityProfile] = [.jarvis, .ultron]

    public static func profile(id: String) -> WisdLivePersonalityProfile {
        allBuiltIn.first(where: { $0.id == id }) ?? .jarvis
    }
}

/// Normalizes Portuguese technical strings, ports, versions, times, dates, and code acronyms
/// before neural audio synthesis so speech models pronounce PT-BR numbers cleanly.
public enum WisdLivePortugueseSpeechNormalizer {
    private static let units = [
        0: "zero", 1: "um", 2: "dois", 3: "três", 4: "quatro",
        5: "cinco", 6: "seis", 7: "sete", 8: "oito", 9: "nove",
    ]
    private static let teens = [
        10: "dez", 11: "onze", 12: "doze", 13: "treze", 14: "quatorze",
        15: "quinze", 16: "dezesseis", 17: "dezessete", 18: "dezoito", 19: "dezenove",
    ]
    private static let tens = [
        20: "vinte", 30: "trinta", 40: "quarenta", 50: "cinquenta",
        60: "sessenta", 70: "setenta", 80: "oitenta", 90: "noventa",
    ]
    private static let hundreds = [
        100: "cento", 200: "duzentos", 300: "trezentos", 400: "quatrocentos", 500: "quinhentos",
        600: "seiscentos", 700: "setecentos", 800: "oitocentos", 900: "novecentos",
    ]

    public static func normalizeForSpeech(_ raw: String, language: WisdLiveLanguage = .ptBR) -> String {
        var text = stripMarkdownFormatting(raw)
        guard language == .ptBR else { return text }

        // Verbaliza horários HH:MM (ex: 14:35 -> "quatorze horas e trinta e cinco minutos")
        text = replaceRegex(text, pattern: #"\b([01]?\d|2[0-3]):([0-5]\d)\b"#) { groups in
            guard let h = Int(groups[1]), let m = Int(groups[2]) else { return groups[0] }
            let hWord = spellInteger(h)
            let hUnit = h == 1 ? "hora" : "horas"
            if m == 0 { return "\(hWord) \(hUnit)" }
            return "\(hWord) \(hUnit) e \(spellInteger(m)) minutos"
        }

        // Verbaliza porcentagens (ex: 95% -> "noventa e cinco por cento")
        text = replaceRegex(text, pattern: #"\b(\d{1,3})%"#) { groups in
            guard let n = Int(groups[1]) else { return groups[0] }
            return "\(spellInteger(n)) por cento"
        }

        // Verbaliza números de até 4 dígitos isolados (ex: porta 8443 -> dígitos individuais para clareza, dias/contagens -> extenso)
        text = replaceRegex(text, pattern: #"(?i)\bporta\s+(\d{2,5})\b"#) { groups in
            let digits = groups[1].compactMap { Int(String($0)) }.compactMap { units[$0] }.joined(separator: " ")
            return "porta \(digits)"
        }

        text = replaceRegex(text, pattern: #"\b(\d{1,4})\b"#) { groups in
            guard let n = Int(groups[1]), n <= 9999 else { return groups[0] }
            return spellInteger(n)
        }

        let acronyms: [(String, String)] = [
            (#"\bPR\b"#, "pê érre"),
            (#"\bSSH\b"#, "ésse ésse agá"),
            (#"\bTLS\b"#, "tê éle ésse"),
            (#"\bDNS\b"#, "dê êne ésse"),
            (#"\bCVE\b"#, "cê vê é"),
            (#"\bURL\b"#, "ú érre éle"),
            (#"\bAPI\b"#, "á pê í"),
            (#"\bCPU\b"#, "cê pê ú"),
            (#"\bGPU\b"#, "gê pê ú"),
            (#"\bRAM\b"#, "rãm"),
            (#"\bms\b"#, "milissegundos"),
        ]
        for (pat, rep) in acronyms {
            text = text.replacingOccurrences(of: pat, with: rep, options: .regularExpression)
        }

        return text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Splits a conversational turn into speakable short incremental clauses so audio starts on the first clause.
    public static func splitIncrementalClauses(_ text: String) -> [String] {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return [] }
        var clauses: [String] = []
        var buffer = ""
        for ch in cleaned {
            buffer.append(ch)
            if ".!?;\n".contains(ch) || (ch == "," && buffer.count >= 42) {
                let item = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
                if !item.isEmpty { clauses.append(item) }
                buffer = ""
            }
        }
        let tail = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty { clauses.append(tail) }
        return clauses
    }

    public static func spellInteger(_ n: Int) -> String {
        if n < 0 { return "menos \(spellInteger(-n))" }
        if n < 10 { return units[n] ?? "\(n)" }
        if n < 20 { return teens[n] ?? "\(n)" }
        if n < 100 {
            let t = (n / 10) * 10
            let u = n % 10
            return u == 0 ? (tens[t] ?? "\(n)") : "\(tens[t] ?? "") e \(units[u] ?? "")"
        }
        if n == 100 { return "cem" }
        if n < 1000 {
            let h = (n / 100) * 100
            let rem = n % 100
            return rem == 0 ? (hundreds[h] ?? "\(n)") : "\(hundreds[h] ?? "") e \(spellInteger(rem))"
        }
        if n < 10000 {
            let k = n / 1000
            let rem = n % 1000
            let kWord = k == 1 ? "mil" : "\(spellInteger(k)) mil"
            if rem == 0 { return kWord }
            let sep = (rem < 100 || rem % 100 == 0) ? " e " : " "
            return "\(kWord)\(sep)\(spellInteger(rem))"
        }
        return "\(n)"
    }

    private static func stripMarkdownFormatting(_ raw: String) -> String {
        var text = raw
        text = text.replacingOccurrences(of: #"```[\s\S]*?```"#, with: " trecho de código omitido ", options: .regularExpression)
        text = text.replacingOccurrences(of: #"`([^`]+)`"#, with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\[([^\]]+)\]\([^)]+\)"#, with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: #"[*_#>]+"#, with: " ", options: .regularExpression)
        return text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func replaceRegex(_ input: String, pattern: String, transform: ([String]) -> String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return input }
        let ns = input as NSString
        let matches = regex.matches(in: input, range: NSRange(location: 0, length: ns.length))
        var result = input
        for match in matches.reversed() {
            var groups: [String] = []
            for idx in 0..<match.numberOfRanges {
                let r = match.range(at: idx)
                groups.append(r.location != NSNotFound ? ns.substring(with: r) : "")
            }
            let replacement = transform(groups)
            if let swiftRange = Range(match.range, in: result) {
                result.replaceSubrange(swiftRange, with: replacement)
            }
        }
        return result
    }
}
