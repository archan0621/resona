import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Mastering Comparison")
                .font(.largeTitle.bold())

            WavInput(title: "Original WAV")
            WavInput(title: "Mastered WAV")

            Spacer(minLength: 0)
        }
        .padding(28)
        .frame(minWidth: 480, minHeight: 300)
    }
}

private struct WavInput: View {
    let title: String

    @State private var isPicking = false
    @State private var isReading = false
    @State private var fileName: String?
    @State private var info: WavInfo?
    @State private var errorMessage: String?

    var body: some View {
        GroupBox {
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    if isReading {
                        ProgressView()
                            .controlSize(.small)
                    } else if let info, let fileName {
                        Text(fileName)
                            .lineLimit(1)
                            .truncationMode(.middle)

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
                }

                Spacer()
                Button("Choose WAV…") { isPicking = true }
                    .accessibilityLabel("Choose \(title)")
                    .disabled(isReading)
            }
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
        info = nil
        fileName = nil
        errorMessage = nil

        Task {
            defer { isReading = false }
            do {
                info = try await Task.detached { try WavInfo(url: url) }.value
                fileName = url.lastPathComponent
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
