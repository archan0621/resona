import Foundation
import ResonaEngine

struct FactorySettings: Equatable, Sendable {
    var intensity: Double = 1
    var targetLUFS: Double? = nil
    var ceiling: Double = -1
    var bassDB: Double = 0
    var midDB: Double = 0
    var trebleDB: Double = 0
    var width: Double = 1
    var bassHz: Double = 100
    var midHz: Double = 1000
    var trebleHz: Double = 8000
    var eqEnabled = true

    private var requestedSettings: ResonaFactorySettings {
        var settings = ResonaFactorySettings()
        settings.intensity = intensity
        settings.ceiling = ceiling
        settings.overrideTarget = targetLUFS != nil
        settings.targetLUFS = targetLUFS ?? 0
        settings.bassDB = bassDB
        settings.midDB = midDB
        settings.trebleDB = trebleDB
        settings.width = width
        settings.bassHz = bassHz
        settings.midHz = midHz
        settings.trebleHz = trebleHz
        return settings
    }

    fileprivate var engineSettings: ResonaFactorySettings {
        var settings = requestedSettings
        if !eqEnabled {
            settings.bassDB = 0
            settings.midDB = 0
            settings.trebleDB = 0
        }
        return settings
    }

    /// Combined trim in dB on an inclusive log grid from 20 Hz to min(20 kHz, 0.49 × rate).
    func eqCurve(rate: Int, count: Int = 128) -> [Double] {
        guard let rate = Int32(exactly: rate), let count = Int32(exactly: count),
              eqEnabled || validationError == nil else { return [] }
        return resonaFactoryEQCurve(engineSettings, rate, count).map { $0 }
    }

    var validationError: String? {
        let error = String(resonaValidateFactorySettings(requestedSettings))
        return error.isEmpty ? nil : error
    }
}

enum FactoryPreset: Int32, CaseIterable, Identifiable, Sendable {
    case balance, preserve, quietLift, snap, weight, open, warm, wide, center, dense
    case switchTest

    static let masteringPresets = allCases.filter { $0 != .switchTest }

    var id: Int32 { rawValue }

    var title: String {
        switch self {
        case .balance: "Balance"
        case .preserve: "Preserve"
        case .quietLift: "Quiet Lift"
        case .snap: "Snap"
        case .weight: "Weight"
        case .open: "Open"
        case .warm: "Warm"
        case .wide: "Wide"
        case .center: "Center"
        case .dense: "Dense"
        case .switchTest: "Switch Test"
        }
    }

    var description: String {
        switch self {
        case .balance: "Clear mids, centered bass, gently controlled peaks"
        case .preserve: "Natural dynamics with a touch of air and attack"
        case .quietLift: "Lift low-level detail and give it room in the mix"
        case .snap: "Bring drum attacks forward and pull the sustain back"
        case .weight: "Fuller bass with harmonics that carry on small speakers"
        case .open: "Bright highs, lifted detail, and a more open low midrange"
        case .warm: "Rounded harmonics, fuller mids, and a softer top"
        case .wide: "Spread the upper image around a tight bass center"
        case .center: "Bring the lead forward and pull the sides inward"
        case .dense: "Compact peaks, bring up quiet sounds, fill out the mids"
        case .switchTest: "Telephone tone with a repeating pulse"
        }
    }
}

struct FactoryPreview: Sendable {
    let url: URL
    let loudness: Double
    let truePeak: Double
    let range: Double
    let peakReduction: Double
    let quietLift: Double
    let lowCut: Double
    let highCut: Double
    let sideScale: Double
    private(set) var targetLUFS: Double = .nan
}

struct FactoryPreviewStorage {
    let requiredBytes: Int64

    init(estimatedPCMBytes: Int64) {
        // Each 32-bit input sample becomes three bytes in every preview.
        // Reserve one block per WAV header and 4 MiB for the batch.
        let bytes = max(0, estimatedPCMBytes)
        let samples = bytes / 4 + (bytes % 4 == 0 ? 0 : 1)
        let count = Int64(FactoryPreset.allCases.count)
        let header: Int64 = 4096
        let margin: Int64 = 4 * 1024 * 1024
        let maximumSamples = ((Int64.max - margin) / count - header) / 3
        requiredBytes = samples > maximumSamples ? .max : (samples * 3 + header) * count + margin
    }

    func check(availableBytes: Int64?) throws {
        guard let availableBytes, availableBytes >= 0, availableBytes < requiredBytes else { return }
        let requiredMB = (requiredBytes - 1) / 1_000_000 + 1
        let availableMB = availableBytes / 1_000_000
        throw InsufficientSpace(errorDescription:
            "Master previews need \(requiredMB) MB of temporary space. Only \(availableMB) MB is available. Free up space or choose a shorter WAV.")
    }

    private struct InsufficientSpace: LocalizedError {
        let errorDescription: String?
    }
}

struct FactoryAudition: Sendable {
    let settings: FactorySettings
    let sourceLoudness: Double
    let sourceTruePeak: Double
    let sourceRange: Double
    let recommended: FactoryPreset
    let recommendationReason: String
    let previews: [FactoryPreset: FactoryPreview]
    private let files: FactoryPreviewFiles

    // Called only after the audio graph releases this entire bank.
    func discardPreviews() { files.storage.discard() }

    static func prepare(source: URL, estimatedPCMBytes: Int64,
                        settings: FactorySettings = .init(),
                        progress: @MainActor @Sendable (Int) -> Void) async throws -> FactoryAudition {
        try Task.checkCancellation()
        let sourceSession = try await Task.detached(priority: .userInitiated) {
            try FactoryRenderSession(source: source, settings: settings, estimatedPCMBytes: estimatedPCMBytes)
        }.value
        // The audition only keeps the rendered files. Release JUCE's source buffer
        // after the batch has drained, even when a render failed.
        defer { sourceSession.close() }
        try Task.checkCancellation()
        let previews = try await sourceSession.renderAll(estimatedPCMBytes: estimatedPCMBytes, progress: progress)
        try Task.checkCancellation()
        return FactoryAudition(settings: settings, sourceLoudness: sourceSession.sourceLoudness,
                               sourceTruePeak: sourceSession.sourceTruePeak, sourceRange: sourceSession.sourceRange,
                               recommended: sourceSession.recommended, recommendationReason: sourceSession.recommendationReason,
                               previews: previews, files: sourceSession.files)
    }
}

private final class FactoryPreviewFiles: Sendable {
    let storage: MasteringDirectory
    var directory: URL { storage.url }

    init(estimatedPCMBytes: Int64) throws {
        let temp = FileManager.default.temporaryDirectory
        let capacity = try? temp.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
        try FactoryPreviewStorage(estimatedPCMBytes: estimatedPCMBytes).check(availableBytes: capacity.map { Int64($0) })
        storage = try MasteringDirectory()
    }
}

private final class FactoryRenderSession: @unchecked Sendable {
    // The handle is read by workers and closed by prepare only after all workers have returned.
    private var handle: OpaquePointer?
    private let settings: FactorySettings
    let files: FactoryPreviewFiles
    let sourceLoudness: Double
    let sourceTruePeak: Double
    let sourceRange: Double
    let recommended: FactoryPreset
    let recommendationReason: String

    init(source: URL, settings: FactorySettings, estimatedPCMBytes: Int64) throws {
        if let error = settings.validationError { throw FactoryError(errorDescription: error) }
        self.settings = settings
        let files = try FactoryPreviewFiles(estimatedPCMBytes: estimatedPCMBytes)

        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        var info = ResonaFactoryInfo()
        guard let session = source.path.withCString({ resonaOpenFactorySession($0, &info) }) else {
            throw FactoryError(errorDescription: String(info.error))
        }

        handle = session
        self.files = files
        sourceLoudness = info.source.integrated
        sourceTruePeak = info.source.truePeak
        sourceRange = info.source.range
        recommended = FactoryPreset(rawValue: info.recommended) ?? .balance
        switch recommended {
        case .quietLift:
            recommendationReason = String(format: "Quieter passages sit %.1f dB below louder sections. Lift their detail gently.", info.quietContrast)
        case .preserve:
            recommendationReason = String(format: "At %.1f LUFS with compact peaks, the mix needs little extra compression.", info.source.integrated)
        case .open:
            recommendationReason = String(format: "Low mids dominate and only %.1f%% of measured energy is above 3.1 kHz. Add air.", info.highShare * 100)
        case .warm:
            recommendationReason = String(format: "The upper bands carry %.1f%% of measured energy with sharp bursts. Soften the highs.", info.highShare * 100)
        default:
            recommendationReason = "No strong tonal or dynamic imbalance stood out. Start with gentle peak control and clearer mids."
        }
    }

    deinit {
        close()
    }

    func close() {
        if let handle {
            resonaCloseFactorySession(handle)
            self.handle = nil
        }
    }

    private func render(_ preset: FactoryPreset) throws -> FactoryPreview {
        guard let handle else { throw FactoryError(errorDescription: "The render session is closed.") }
        let output = files.directory.appendingPathComponent(preset.title + ".wav")
        let result = output.path.withCString {
            resonaRenderFactoryConfigured(handle, preset.rawValue, $0, settings.engineSettings)
        }
        let error = String(result.error)
        guard error.isEmpty else { throw FactoryError(errorDescription: error) }
        return FactoryPreview(
            url: output, loudness: result.output.integrated, truePeak: result.output.truePeak,
            range: result.output.range, peakReduction: result.limiterReduction, quietLift: result.quietLift,
            lowCut: result.dynamicLowCut, highCut: result.dynamicHighCut, sideScale: result.highSideScale,
            targetLUFS: result.targetLUFS
        )
    }

    func renderAll(estimatedPCMBytes: Int64, progress: @MainActor @Sendable (Int) -> Void)
        async throws -> [FactoryPreset: FactoryPreview] {
        let presets = FactoryPreset.allCases
        let workers = OperationQueue()
        workers.qualityOfService = .userInitiated
        let system = ProcessInfo.processInfo
        let budget = min(Int64(system.physicalMemory / 6), 1_280 * 1_024 * 1_024)
        let memorySlots = max(1, Int(budget / max(1, estimatedPCMBytes)))
        // Each worker owns a full-size PCM copy. Keep simultaneous renders within the memory budget.
        workers.maxConcurrentOperationCount = min(FactoryPreset.masteringPresets.count, max(1, system.activeProcessorCount), memorySlots)

        return try await withThrowingTaskGroup(of: (FactoryPreset, FactoryPreview).self) { group in
            for preset in presets {
                group.addTask {
                    try Task.checkCancellation()
                    // The queue runs outside the Swift task. Signal cancellation
                    // without dropping a block that must resume its continuation.
                    let cancellation = Progress(totalUnitCount: 1)
                    let preview: FactoryPreview = try await withTaskCancellationHandler {
                        try await withCheckedThrowingContinuation { continuation in
                            workers.addOperation {
                                do {
                                    guard !cancellation.isCancelled else { throw CancellationError() }
                                    continuation.resume(returning: try self.render(preset))
                                } catch {
                                    continuation.resume(throwing: error)
                                }
                            }
                        }
                    } onCancel: {
                        cancellation.cancel()
                    }
                    try Task.checkCancellation()
                    return (preset, preview)
                }
            }

            var previews: [FactoryPreset: FactoryPreview] = [:]
            for try await (preset, preview) in group {
                try Task.checkCancellation()
                previews[preset] = preview
                await progress(previews.count)
            }
            return previews
        }
    }

    private struct FactoryError: LocalizedError {
        let errorDescription: String?
    }
}
