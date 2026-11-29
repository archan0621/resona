import Foundation
import ResonaEngine

struct MasteringPreset: Codable, Sendable {
    struct GainPoint: Codable, Sendable, Identifiable {
        let input: Double
        let gain: Double

        var id: Double { input }
    }

    var name = ""
    var lowFrequency = 90.0
    var lowGain = 0.0
    var midFrequency = 750.0
    var midGain = 0.0
    var midQ = 1.0
    var highFrequency = 6_000.0
    var highGain = 0.0
    var threshold = -18.0
    var ratio = 1.0
    var attackMs = 20.0
    var releaseMs = 120.0
    var outputGain = 0.0
    var ceiling = -1.0
    private var stereoWidth: Double?
    private(set) var gainCurve: [GainPoint]?

    var widthPercent: Double {
        get { stereoWidth ?? 100 }
        set { stereoWidth = newValue }
    }

    init() {}

    init(settings: ResonaMasteringSettings) {
        lowFrequency = settings.lowFrequency
        lowGain = settings.lowGain
        midFrequency = settings.midFrequency
        midGain = settings.midGain
        midQ = settings.midQ
        highFrequency = settings.highFrequency
        highGain = settings.highGain
        threshold = settings.threshold
        ratio = settings.ratio
        attackMs = settings.attackMs
        releaseMs = settings.releaseMs
        outputGain = settings.outputGain
        ceiling = settings.ceiling
        widthPercent = settings.stereoWidth
        if !settings.gainCurve.isEmpty {
            gainCurve = settings.gainCurve.map { GainPoint(input: $0.levelDb, gain: $0.gainDb) }
        }
    }

    private var engineSettings: ResonaMasteringSettings {
        var settings = ResonaMasteringSettings()
        settings.lowFrequency = lowFrequency
        settings.lowGain = lowGain
        settings.midFrequency = midFrequency
        settings.midGain = midGain
        settings.midQ = midQ
        settings.highFrequency = highFrequency
        settings.highGain = highGain
        settings.threshold = threshold
        settings.ratio = ratio
        settings.attackMs = attackMs
        settings.releaseMs = releaseMs
        settings.outputGain = outputGain
        settings.ceiling = ceiling
        settings.stereoWidth = widthPercent
        for point in gainCurve ?? [] {
            var nativePoint = ResonaGainPoint()
            nativePoint.levelDb = point.input
            nativePoint.gainDb = point.gain
            settings.gainCurve.push_back(nativePoint)
        }
        return settings
    }

    var validationError: String? {
        let message = String(resonaValidateMastering(engineSettings))
        return message.isEmpty ? nil : message
    }

    nonisolated func render(source: URL, output: URL) throws {
        let isScoped = source.startAccessingSecurityScopedResource()
        defer { if isScoped { source.stopAccessingSecurityScopedResource() } }

        let message = source.path.withCString { sourcePath in
            output.path.withCString { outputPath in
                String(resonaRenderMaster(sourcePath, outputPath, engineSettings))
            }
        }
        if !message.isEmpty {
            throw RenderError(errorDescription: message)
        }
    }

    private struct RenderError: LocalizedError {
        let errorDescription: String?
    }
}

enum MasteringPresetLibrary {
    static let storageKey = "masteringPresets"

    static func load(_ data: Data) throws -> [MasteringPreset] {
        data.isEmpty ? [] : try JSONDecoder().decode([MasteringPreset].self, from: data)
    }

    static func save(_ preset: MasteringPreset, in data: Data, replaceExisting: Bool) throws -> Data {
        var presets = try load(data)
        if let index = presets.firstIndex(where: { $0.name == preset.name }) {
            guard replaceExisting else { throw SaveError.duplicateName }
            presets[index] = preset
        } else {
            presets.append(preset)
            presets.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        return try JSONEncoder().encode(presets)
    }

    private enum SaveError: LocalizedError {
        case duplicateName

        var errorDescription: String? { "That preset name is already in use." }
    }
}
