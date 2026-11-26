import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @State private var original: WavSelection?
    @State private var mastered: WavSelection?
    @State private var result: ComparisonResult?
    @State private var errorMessage: String?
    @State private var isAnalyzing = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text("Mastering Comparison")
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)

                HStack(alignment: .top, spacing: 12) {
                    WavInput(title: "Original WAV", selection: $original, onChange: clearResult)
                    WavInput(title: "Mastered WAV", selection: $mastered, onChange: clearResult)
                }
                .disabled(isAnalyzing)

                HStack(spacing: 12) {
                    Button("Analyze") { compare() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .keyboardShortcut(.defaultAction)
                        .disabled(original == nil || mastered == nil || isAnalyzing)

                    if isAnalyzing {
                        ProgressView("Analyzing WAVs…")
                            .controlSize(.small)
                    }
                }

                if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.circle")
                        .foregroundStyle(.red)
                }
                if let result {
                    ComparisonReport(result: result)
                }
            }
            .padding(28)
            .frame(maxWidth: 1_100)
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .frame(minWidth: 700, minHeight: 420)
    }

    private func clearResult() {
        result = nil
        errorMessage = nil
    }

    private func compare() {
        guard let original = original?.url, let mastered = mastered?.url else { return }
        clearResult()
        isAnalyzing = true
        Task {
            defer { isAnalyzing = false }
            do {
                result = try await Task.detached(priority: .userInitiated) {
                    try ComparisonResult(original: original, mastered: mastered)
                }.value
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

private struct WavSelection: Sendable {
    let url: URL
    let info: WavInfo
}

private struct WavInput: View {
    let title: String
    @Binding var selection: WavSelection?
    let onChange: () -> Void

    @State private var isPicking = false
    @State private var isReading = false
    @State private var errorMessage: String?

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                if isReading {
                    ProgressView("Reading WAV…")
                        .controlSize(.small)
                } else if let selection {
                    Text(selection.url.lastPathComponent)
                        .fontWeight(.medium)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(selection.url.lastPathComponent)

                    let info = selection.info
                    Text("\(info.sampleRate / 1_000, format: .number) kHz · \(info.bitsPerSample)-bit · \(info.channelCount) ch · \(info.duration, format: .number.precision(.fractionLength(2))) s")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("No file selected")
                        .foregroundStyle(.secondary)
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                Button(selection == nil ? "Choose WAV…" : "Replace WAV…") { isPicking = true }
                    .accessibilityLabel("Choose \(title)")
                    .disabled(isReading)
            }
            .frame(maxWidth: .infinity, minHeight: 78, alignment: .topLeading)
            .padding(6)
        } label: {
            Label(title, systemImage: "waveform")
        }
        .fileImporter(isPresented: $isPicking, allowedContentTypes: [.wav]) { result in
            switch result {
            case .success(let url):
                read(url)
            case .failure(let error):
                errorMessage = error.localizedDescription
            }
        }
    }

    private func read(_ url: URL) {
        isReading = true
        selection = nil
        errorMessage = nil
        onChange()

        Task {
            defer { isReading = false }
            do {
                selection = try await Task.detached(priority: .userInitiated) {
                    try WavSelection(url: url, info: WavInfo(url: url))
                }.value
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
