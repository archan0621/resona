import Foundation
import ResonaEngine

struct ComparisonResult: Sendable {
    struct Loudness: Sendable {
        let integrated: Double
        let truePeak: Double
        let range: Double

        fileprivate init(_ reading: ResonaLoudness) {
            integrated = reading.integrated
            truePeak = reading.truePeak
            range = reading.range
        }
    }

    struct Level: Sendable, Identifiable {
        let seconds: Double
        let original: Double
        let mastered: Double

        var id: Double { seconds }
    }

    struct Band: Sendable, Identifiable {
        let lowHz: Double
        let highHz: Double
        let change: Double
        let timeSpread: Double

        var id: Double { lowHz }

        var rangeLabel: String {
            let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...1))
            return "\(lowHz.formatted(format))–\(highHz.formatted(format)) Hz"
        }

        var label: String {
            func frequency(_ value: Double) -> String {
                value >= 1_000
                    ? "\((value / 1_000).formatted(.number.precision(.fractionLength(0...2))))k"
                    : value.formatted(.number.precision(.fractionLength(0)))
            }
            return "\(frequency(lowHz))–\(frequency(highHz))"
        }
    }

    struct Aligned: Sendable {
        let offsetSeconds: Double
        let overlapSeconds: Double
        let correlation: Double
        let rmsChange: Double
        let crestChange: Double
        let loudVsQuietGain: Double
        let originalWidth: Double
        let masteredWidth: Double
        let originalStereoCorrelation: Double
        let masteredStereoCorrelation: Double
        let levels: [Level]
        let bands: [Band]
    }

    struct PresetCheck: Sendable {
        let rendered: Loudness
        let quietError: Double
        let loudError: Double
        let meanBandError: Double
        let maxBandError: Double
        let referenceStereoWidth: Double
        let renderedStereoWidth: Double
        let shortPeakError: Double
        let shortStereoError: Double
        let bands: [Band]
    }

    let original: Loudness
    let mastered: Loudness
    let alignmentIssue: String?
    let aligned: Aligned?
    let preset: MasteringPreset?
    let presetCheck: PresetCheck?

    nonisolated init(original originalURL: URL, mastered masteredURL: URL) throws {
        let originalAccess = originalURL.startAccessingSecurityScopedResource()
        let masteredAccess = masteredURL.startAccessingSecurityScopedResource()
        defer {
            if originalAccess { originalURL.stopAccessingSecurityScopedResource() }
            if masteredAccess { masteredURL.stopAccessingSecurityScopedResource() }
        }

        let result = originalURL.path.withCString { originalPath in
            masteredURL.path.withCString { masteredPath in
                resonaCompareWavs(originalPath, masteredPath)
            }
        }

        let error = String(result.error)
        guard error.isEmpty else { throw ReadError(errorDescription: error) }

        original = Loudness(result.originalLoudness)
        mastered = Loudness(result.masteredLoudness)
        let issue = String(result.alignmentIssue)
        alignmentIssue = issue.isEmpty ? nil : issue
        preset = result.hasPreset ? MasteringPreset(settings: result.preset) : nil
        let check = result.presetCheck
        presetCheck = check.available ? PresetCheck(
            rendered: Loudness(check.rendered),
            quietError: check.quietError,
            loudError: check.loudError,
            meanBandError: check.meanBandError,
            maxBandError: check.maxBandError,
            referenceStereoWidth: check.referenceStereoWidth,
            renderedStereoWidth: check.renderedStereoWidth,
            shortPeakError: check.shortPeakError,
            shortStereoError: check.shortStereoError,
            bands: check.bands.map { Band(lowHz: $0.lowHz, highHz: $0.highHz, change: $0.change, timeSpread: $0.timeSpread) }
        ) : nil
        aligned = issue.isEmpty ? Aligned(
            offsetSeconds: result.offsetSeconds,
            overlapSeconds: result.overlapSeconds,
            correlation: result.correlation,
            rmsChange: result.rmsChange,
            crestChange: result.crestChange,
            loudVsQuietGain: result.loudVsQuietGain,
            originalWidth: result.originalWidth,
            masteredWidth: result.masteredWidth,
            originalStereoCorrelation: result.originalStereoCorrelation,
            masteredStereoCorrelation: result.masteredStereoCorrelation,
            levels: result.levels.map { Level(seconds: $0.seconds, original: $0.original, mastered: $0.mastered) },
            bands: result.bands.map { Band(lowHz: $0.lowHz, highHz: $0.highHz, change: $0.change, timeSpread: $0.timeSpread) }
        ) : nil
    }

    private struct ReadError: LocalizedError {
        let errorDescription: String?
    }
}
