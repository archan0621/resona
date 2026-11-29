import Foundation
import ResonaEngine

struct WavInfo: Sendable {
    let sampleRate: Double
    let sampleCount: Int64
    let channelCount: Int
    let bitsPerSample: Int

    var duration: TimeInterval { Double(sampleCount) / sampleRate }

    nonisolated init(url: URL) throws {
        let hasScopedAccess = url.startAccessingSecurityScopedResource()
        defer {
            if hasScopedAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }

        let info = url.path.withCString { resonaInspectWav($0) }
        guard info.sampleRate > 0 else {
            throw ReadError.unreadableWav
        }

        sampleRate = info.sampleRate
        sampleCount = info.sampleCount
        channelCount = Int(info.channelCount)
        bitsPerSample = Int(info.bitsPerSample)
    }

    private enum ReadError: LocalizedError {
        case unreadableWav

        var errorDescription: String? {
            "Resona couldn’t read this WAV file. Choose a valid WAV with audio data."
        }
    }
}
