import Darwin
import Foundation
import Metal

/// Adaptive hardware tier classified by unified physical memory on Apple Silicon.
public enum WisdLiveHardwareTier: String, Codable, CaseIterable, Sendable {
    case lightweight = "Lightweight"
    case balanced = "Balanced"
    case performance = "Performance"
    case highPerformance = "High Performance"
    case maximumQuality = "Maximum Quality"

    public var minimumRAMGB: Double {
        switch self {
        case .lightweight: return 8
        case .balanced: return 16
        case .performance: return 24
        case .highPerformance: return 32
        case .maximumQuality: return 64
        }
    }

    public var summaryDescription: String {
        switch self {
        case .lightweight: return "8 GB — Baixo consumo (< 3,0 GB Metal), quantização 4-bit"
        case .balanced: return "16 GB — Execução local equilibrada (4-bit / 8-bit híbrido)"
        case .performance: return "24 GB — Full-duplex 8-bit nativo com folga térmica"
        case .highPerformance: return "32 GB — Alta qualidade e múltiplos contextos simultâneos"
        case .maximumQuality: return "64 GB+ — Precisão máxima (BF16 / 8-bit) sem swap"
        }
    }

    public static func classify(physicalRAMGB: Double) -> WisdLiveHardwareTier {
        if physicalRAMGB >= 60 { return .maximumQuality }
        if physicalRAMGB >= 30 { return .highPerformance }
        if physicalRAMGB >= 22 { return .performance }
        if physicalRAMGB >= 14 { return .balanced }
        return .lightweight
    }
}

/// Supported speech-to-speech and neural voice engine backends evaluated for WisdAI Live.
public enum WisdLiveEngineKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case lfm3AudioMLX4Bit = "lfm3_mlx_q4"
    case lfm3PlusJarvisCloneMLX = "lfm3_plus_qwen3_jarvis_q4"
    case haruFullDuplexMLX8Bit = "haru_mlx_q8"
    case haruFullDuplexMLXBF16 = "haru_mlx_bf16"
    case personaPlexMLX8Bit = "personaplex_mlx_q8"

    public var id: String { rawValue }

    public var isImplemented: Bool {
        self == .lfm3AudioMLX4Bit || self == .lfm3PlusJarvisCloneMLX
    }

    public var displayName: String {
        switch self {
        case .lfm3AudioMLX4Bit: return "LFM3-Audio-2B (MLX 4-bit)"
        case .lfm3PlusJarvisCloneMLX: return "LFM3-Audio-2B + JARVIS Clone (Qwen3-TTS 0.6B MLX 4-bit)"
        case .haruFullDuplexMLX8Bit: return "Haru-4B Full-Duplex 7.5 Hz (MLX 8-bit)"
        case .haruFullDuplexMLXBF16: return "Haru-4B Full-Duplex 7.5 Hz (MLX BF16)"
        case .personaPlexMLX8Bit: return "NVIDIA PersonaPlex-7B (MLX 8-bit — Inglês)"
        }
    }

    public var quantizationLabel: String {
        switch self {
        case .lfm3AudioMLX4Bit, .lfm3PlusJarvisCloneMLX: return "4-bit MLX (codec BF16)"
        case .haruFullDuplexMLX8Bit, .personaPlexMLX8Bit: return "8-bit MLX"
        case .haruFullDuplexMLXBF16: return "BF16"
        }
    }

    public var requiredMetalWorkingSetGB: Double {
        switch self {
        case .lfm3AudioMLX4Bit: return 2.2
        case .lfm3PlusJarvisCloneMLX: return 3.4
        case .haruFullDuplexMLX8Bit: return 7.4
        case .haruFullDuplexMLXBF16: return 11.4
        case .personaPlexMLX8Bit: return 10.6
        }
    }

    public var minimumSystemRAMGB: Double {
        switch self {
        case .lfm3AudioMLX4Bit, .lfm3PlusJarvisCloneMLX: return 8.0
        case .haruFullDuplexMLX8Bit, .personaPlexMLX8Bit: return 16.0
        case .haruFullDuplexMLXBF16: return 24.0
        }
    }

    public var diskDownloadGB: Double {
        switch self {
        case .lfm3AudioMLX4Bit: return 1.75
        case .lfm3PlusJarvisCloneMLX: return 3.46
        case .haruFullDuplexMLX8Bit: return 6.62
        case .haruFullDuplexMLXBF16: return 10.56
        case .personaPlexMLX8Bit: return 9.10
        }
    }

    public var supportsPortugueseBR: Bool {
        switch self {
        case .personaPlexMLX8Bit: return false
        case .lfm3AudioMLX4Bit, .lfm3PlusJarvisCloneMLX, .haruFullDuplexMLX8Bit, .haruFullDuplexMLXBF16:
            return true
        }
    }

    public var supportsZeroShotVoiceCloning: Bool {
        switch self {
        case .lfm3AudioMLX4Bit: return false
        case .lfm3PlusJarvisCloneMLX, .haruFullDuplexMLX8Bit, .haruFullDuplexMLXBF16, .personaPlexMLX8Bit:
            return true
        }
    }

    public var licenseSummary: String {
        switch self {
        case .lfm3AudioMLX4Bit, .lfm3PlusJarvisCloneMLX: return "LFM Open License v1.0 / Apache 2.0"
        case .haruFullDuplexMLX8Bit, .haruFullDuplexMLXBF16: return "Apache 2.0"
        case .personaPlexMLX8Bit: return "NVIDIA Open Model License (Gated)"
        }
    }
}

public enum WisdLiveCompatibilityState: Equatable, Sendable {
    case compatible
    case warning(reason: String)
    case incompatible(reason: String, alternatives: [WisdLiveEngineKind])
}

public struct WisdLiveEngineCompatibilityReport: Identifiable, Equatable, Sendable {
    public let engine: WisdLiveEngineKind
    public let state: WisdLiveCompatibilityState
    public var id: String { engine.rawValue }

    public var isRunnable: Bool {
        if case .incompatible = state { return false }
        return true
    }
}

/// Live telemetry snapshot of the Mac's CPU, Metal GPU, memory pressure, thermal state, and power.
public struct WisdLiveHardwareSnapshot: Equatable, Sendable {
    public let chipName: String
    public let gpuName: String
    public let cpuTotalCores: Int
    public let cpuPerformanceCores: Int
    public let cpuEfficiencyCores: Int
    public let physicalRAMBytes: UInt64
    public let physicalRAMGB: Double
    public let metalRecommendedWorkingSetGB: Double
    public let availableProcessMemoryMB: Double
    public let freeSystemMemoryMB: Double
    public let compressedMemoryMB: Double
    public let freeDiskGB: Double
    public let thermalState: ProcessInfo.ThermalState
    public let isLowPowerModeEnabled: Bool
    public let memoryPressureLevel: String
    public let tier: WisdLiveHardwareTier
    public let capturedAt: Date

    public var thermalLabel: String {
        switch thermalState {
        case .nominal: return "Nominal"
        case .fair: return "Moderado"
        case .serious: return "Elevado"
        case .critical: return "Crítico"
        @unknown default: return "Desconhecido"
        }
    }

    public var energyLabel: String {
        isLowPowerModeEnabled ? "Economia de energia" : "Desempenho normal"
    }

    public var shouldPauseHeavyInference: Bool {
        Self.shouldPauseHeavyInference(thermalState: thermalState, memoryPressureLevel: memoryPressureLevel)
    }

    static func shouldPauseHeavyInference(
        thermalState: ProcessInfo.ThermalState, memoryPressureLevel: String
    ) -> Bool {
        thermalState == .critical || memoryPressureLevel == "Crítica"
    }

    public var safeMetalBudgetGB: Double {
        let hardCeiling = max(1.8, min(metalRecommendedWorkingSetGB * 0.85, (availableProcessMemoryMB / 1024.0) + 1.2))
        if thermalState == .serious || memoryPressureLevel == "Moderada" {
            return max(1.6, hardCeiling * 0.75)
        }
        return hardCeiling
    }
}

/// Probes real Apple Silicon capabilities and validates model compatibility without silent degradation.
public enum WisdLiveHardwareInspector {
    public static func captureSnapshot() -> WisdLiveHardwareSnapshot {
        let physicalBytes = ProcessInfo.processInfo.physicalMemory
        let ramGB = Double(physicalBytes) / 1_073_741_824.0

        let metalDevice = MTLCreateSystemDefaultDevice()
        let gpuName = metalDevice?.name ?? "Apple Silicon GPU"
        let workingSetBytes = metalDevice?.recommendedMaxWorkingSetSize ?? UInt64(ramGB * 0.66 * 1_073_741_824.0)
        let workingSetGB = Double(workingSetBytes) / 1_073_741_824.0

        let vm = readMachVMStatsMB()
        let procAvailableMB = vm.availableMB
        let kernelPressure = sysctlInt("kern.memorystatus_vm_pressure_level")
        let diskFreeGB = readFreeDiskGB()
        let thermal = ProcessInfo.processInfo.thermalState
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled

        let pressure: String
        if kernelPressure == 4 {
            pressure = "Crítica"
        } else if kernelPressure == 2 {
            pressure = "Moderada"
        } else {
            pressure = kernelPressure == 1 ? "Normal" : "Indisponível"
        }

        return WisdLiveHardwareSnapshot(
            chipName: sysctlString("machdep.cpu.brand_string") ?? "Apple Silicon",
            gpuName: gpuName,
            cpuTotalCores: sysctlInt("hw.ncpu"),
            cpuPerformanceCores: sysctlInt("hw.perflevel0.logicalcpu"),
            cpuEfficiencyCores: sysctlInt("hw.perflevel1.logicalcpu"),
            physicalRAMBytes: physicalBytes,
            physicalRAMGB: (ramGB * 100).rounded() / 100,
            metalRecommendedWorkingSetGB: (workingSetGB * 100).rounded() / 100,
            availableProcessMemoryMB: (procAvailableMB * 10).rounded() / 10,
            freeSystemMemoryMB: vm.freeMB,
            compressedMemoryMB: vm.compressedMB,
            freeDiskGB: diskFreeGB,
            thermalState: thermal,
            isLowPowerModeEnabled: lowPower,
            memoryPressureLevel: pressure,
            tier: WisdLiveHardwareTier.classify(physicalRAMGB: ramGB),
            capturedAt: Date()
        )
    }

    public static func evaluateCompatibility(
        for engine: WisdLiveEngineKind,
        languageCode: String,
        snapshot: WisdLiveHardwareSnapshot
    ) -> WisdLiveEngineCompatibilityReport {
        if !engine.isImplemented {
            return WisdLiveEngineCompatibilityReport(engine: engine, state: .incompatible(
                reason: "Este motor ainda não está integrado ao WisdAI Live.",
                alternatives: compatibleAlternatives(for: languageCode, snapshot: snapshot)
            ))
        }
        if languageCode.lowercased().hasPrefix("pt") && !engine.supportsPortugueseBR {
            return WisdLiveEngineCompatibilityReport(
                engine: engine,
                state: .incompatible(
                    reason: "\(engine.displayName) suporta apenas inglês (en) e não entrega português brasileiro nativo.",
                    alternatives: compatibleAlternatives(for: languageCode, snapshot: snapshot)
                )
            )
        }
        if snapshot.physicalRAMGB + 0.5 < engine.minimumSystemRAMGB ||
            engine.requiredMetalWorkingSetGB > snapshot.metalRecommendedWorkingSetGB * 0.98 {
            return WisdLiveEngineCompatibilityReport(
                engine: engine,
                state: .incompatible(
                    reason: String(
                        format: "Requer ≥ %.0f GB de RAM unificada e ~%.1f GB em Metal (este Mac possui %.0f GB RAM / teto Metal %.2f GB).",
                        engine.minimumSystemRAMGB,
                        engine.requiredMetalWorkingSetGB,
                        snapshot.physicalRAMGB,
                        snapshot.metalRecommendedWorkingSetGB
                    ),
                    alternatives: compatibleAlternatives(for: languageCode, snapshot: snapshot)
                )
            )
        }
        if snapshot.thermalState == .critical || snapshot.memoryPressureLevel == "Crítica" {
            return WisdLiveEngineCompatibilityReport(
                engine: engine,
                state: .warning(reason: "Pressão térmica ou de memória crítica detectada; execução pode ser pausada para proteger o macOS e os agentes do WisdAI.")
            )
        }
        if snapshot.freeDiskGB < engine.diskDownloadGB + 2.0 {
            return WisdLiveEngineCompatibilityReport(
                engine: engine,
                state: .warning(reason: String(
                    format: "Espaço em disco apertado (%.1f GB livres para ~%.2f GB de pesos). Verifique se o modelo já está em cache antes de baixar.",
                    snapshot.freeDiskGB,
                    engine.diskDownloadGB
                ))
            )
        }
        return WisdLiveEngineCompatibilityReport(engine: engine, state: .compatible)
    }

    public static func compatibleAlternatives(for languageCode: String, snapshot: WisdLiveHardwareSnapshot) -> [WisdLiveEngineKind] {
        WisdLiveEngineKind.allCases.filter { candidate in
            let langOK = !languageCode.lowercased().hasPrefix("pt") || candidate.supportsPortugueseBR
            let memOK = snapshot.physicalRAMGB + 0.5 >= candidate.minimumSystemRAMGB &&
                candidate.requiredMetalWorkingSetGB <= snapshot.metalRecommendedWorkingSetGB * 0.98
            return candidate.isImplemented && langOK && memOK
        }
    }

    public static func recommendedDefaultEngine(for languageCode: String, snapshot: WisdLiveHardwareSnapshot) -> WisdLiveEngineKind {
        .lfm3AudioMLX4Bit
    }

    private static func sysctlString(_ name: String) -> String? {
        var size: Int = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
        return String(cString: buf)
    }

    private static func sysctlInt(_ name: String) -> Int {
        var val: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &val, &size, nil, 0) == 0 else { return 0 }
        return Int(val)
    }

    private static func readMachVMStatsMB() -> (freeMB: Double, availableMB: Double, compressedMB: Double) {
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        var vmStats = vm_statistics64()
        let result = withUnsafeMutablePointer(to: &vmStats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(mach_host_self(), HOST_VM_INFO64, intPtr, &count)
            }
        }
        guard result == KERN_SUCCESS else { return (0, 2048, 0) }
        var pageSize: vm_size_t = 16384
        host_page_size(mach_host_self(), &pageSize)
        let mb = Double(pageSize) / (1024.0 * 1024.0)
        let freeMB = (Double(vmStats.free_count) * mb * 10).rounded() / 10
        let availableMB = (Double(vmStats.free_count + vmStats.inactive_count + vmStats.purgeable_count) * mb * 10).rounded() / 10
        let compressedMB = (Double(vmStats.compressor_page_count) * mb * 10).rounded() / 10
        return (freeMB: freeMB, availableMB: availableMB, compressedMB: compressedMB)
    }

    private static func readFreeDiskGB() -> Double {
        let home = FileManager.default.homeDirectoryForCurrentUser
        if let vals = try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let bytes = vals.volumeAvailableCapacityForImportantUsage {
            return (Double(bytes) / 1_073_741_824.0 * 100).rounded() / 100
        }
        return 0
    }
}
