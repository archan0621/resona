import Charts
import SwiftUI

struct ComparisonReport: View {
    let result: ComparisonResult
    private let originalColor = Color(nsColor: .systemGray)
    private let masteredColor = Color.accentColor

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let check = result.presetCheck {
                presetCheck(check)
            }

            GroupBox("Loudness · Full files") {
                Grid(alignment: .trailing, horizontalSpacing: 24, verticalSpacing: 9) {
                    tableHeader()
                    Divider().gridCellUnsizedAxes(.horizontal)
                    metric("Integrated loudness", result.original.integrated, result.mastered.integrated, unit: "LUFS", deltaUnit: "LU")
                    metric("True peak", result.original.truePeak, result.mastered.truePeak, unit: "dBTP", deltaUnit: "dB")
                    metric("Loudness range", result.original.range, result.mastered.range, unit: "LU")
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if let issue = result.alignmentIssue {
                Label(issue, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }

            if let aligned = result.aligned {
                alignmentSummary(aligned)
                dynamics(aligned)
                spectrum(aligned)
                stereo(aligned)
            }
        }
    }

    private func tableHeader(_ first: String = "Original", _ second: String = "Mastered") -> some View {
        GridRow {
            Color.clear
                .frame(width: 1, height: 1)
                .accessibilityHidden(true)
            Text(first)
            Text(second)
            Text("Change")
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(.secondary)
    }

    private func presetCheck(_ check: ComparisonResult.PresetCheck) -> some View {
        GroupBox("Preset check · This song") {
            VStack(alignment: .leading, spacing: 14) {
                Grid(alignment: .trailing, horizontalSpacing: 24, verticalSpacing: 9) {
                    tableHeader("Reference", "Preset render")
                    Divider().gridCellUnsizedAxes(.horizontal)
                    metric("Integrated loudness", result.mastered.integrated, check.rendered.integrated, unit: "LUFS", deltaUnit: "LU")
                    metric("True peak", result.mastered.truePeak, check.rendered.truePeak, unit: "dBTP", deltaUnit: "dB")
                    metric("Loudness range", result.mastered.range, check.rendered.range, unit: "LU")
                    if check.referenceStereoWidth.isFinite && check.renderedStereoWidth.isFinite {
                        metric("Side relative to mid", check.referenceStereoWidth, check.renderedStereoWidth, unit: "dB")
                    }
                }
                HStack(spacing: 24) {
                    reading("Quiet sections vs. reference", check.quietError)
                    reading("Loud sections vs. reference", check.loudError)
                }
                Text("Mean 20 ms peak error \(number(check.shortPeakError, "dB")) · Stereo width error \(number(check.shortStereoError, "dB"))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if check.meanBandError.isFinite {
                    DisclosureGroup("Level-matched band error · Mean \(number(check.meanBandError, "dB", digits: 2)) · Worst \(number(check.maxBandError, "dB", digits: 2))") {
                        bandValues(check.bands)
                    }
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func metric(_ title: String, _ original: Double, _ mastered: Double,
                        unit: String = "", deltaUnit: String? = nil, digits: Int = 1) -> some View {
        GridRow {
            Text(title)
                .gridColumnAlignment(.leading)
            Text(number(original, unit, digits: digits))
            Text(number(mastered, unit, digits: digits))
            Text(number(mastered - original, deltaUnit ?? unit, signed: true, digits: digits))
                .fontWeight(.semibold)
        }
        .monospacedDigit()
    }

    private func alignmentSummary(_ report: ComparisonResult.Aligned) -> some View {
        let offset = report.offsetSeconds * 1_000
        let offsetText = abs(offset) < 0.005
            ? "No measurable offset"
            : "Master starts \(number(abs(offset), "ms", digits: 2)) \(offset > 0 ? "later" : "earlier")"
        return VStack(alignment: .leading, spacing: 4) {
            Label("Time alignment", systemImage: "checkmark.circle")
                .font(.headline)
            Text("\(offsetText) · \(number(report.overlapSeconds, "s")) overlap · \(number(report.correlation, "", digits: 2)) match correlation")
                .foregroundStyle(.secondary)
        }
    }

    private func dynamics(_ report: ComparisonResult.Aligned) -> some View {
        GroupBox("Dynamics · Aligned audio") {
            VStack(alignment: .leading, spacing: 12) {
                Chart {
                    ForEach(report.levels) { point in
                        LineMark(
                            x: .value("Time", point.seconds),
                            y: .value("RMS", max(-90, point.original)),
                            series: .value("File", "Original")
                        )
                        .foregroundStyle(by: .value("File", "Original"))
                        .lineStyle(StrokeStyle(lineWidth: 2, dash: [5, 3]))
                        LineMark(
                            x: .value("Time", point.seconds),
                            y: .value("RMS", max(-90, point.mastered)),
                            series: .value("File", "Mastered")
                        )
                        .foregroundStyle(by: .value("File", "Mastered"))
                        .lineStyle(StrokeStyle(lineWidth: 2))
                    }
                }
                .chartForegroundStyleScale(["Original": originalColor, "Mastered": masteredColor])
                .chartXAxisLabel("Time in original (s)")
                .chartYAxisLabel("RMS (dBFS)")
                .accessibilityLabel("Aligned original and mastered RMS over time")
                .frame(height: 205)

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 24) { dynamicsMetrics(report) }
                    VStack(alignment: .leading, spacing: 12) { dynamicsMetrics(report) }
                }
            }
            .padding(8)
        }
    }

    @ViewBuilder
    private func dynamicsMetrics(_ report: ComparisonResult.Aligned) -> some View {
        reading("RMS change", report.rmsChange)
        reading("Crest factor change", report.crestChange)
        reading("Loud vs. quiet gain", report.loudVsQuietGain)
    }

    private func reading(_ label: String, _ value: Double) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(number(value, "dB", signed: true))
                .font(.headline.monospacedDigit())
        }
        .accessibilityElement(children: .combine)
    }

    private func spectrum(_ report: ComparisonResult.Aligned) -> some View {
        GroupBox("Frequency balance · Level matched") {
            VStack(alignment: .leading, spacing: 8) {
                if report.bands.contains(where: { $0.change.isFinite }) {
                    Chart {
                        RuleMark(y: .value("No change", 0))
                            .foregroundStyle(.secondary)
                        ForEach(report.bands.filter { $0.change.isFinite }) { band in
                            BarMark(x: .value("Frequency band", band.label),
                                    y: .value("Change", band.change))
                                .foregroundStyle(band.change >= 0 ? masteredColor : Color.teal)
                                .accessibilityLabel(band.rangeLabel)
                                .accessibilityValue(number(band.change, "dB", signed: true, digits: 2))
                        }
                    }
                    .chartXScale(domain: report.bands.map(\.label))
                    .chartYScale(domain: spectrumDomain(report))
                    .chartXAxisLabel("Frequency band (Hz)")
                    .chartYAxisLabel("Change (dB)")
                    .accessibilityLabel("Mastered frequency balance relative to the original")
                    .frame(height: 205)
                    bandValues(report.bands)

                    Text("Overall RMS gain is removed. Spread measures the variation across time (10th–90th percentile).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("The aligned audio is too short or has too little signal for a band comparison.")
                        .foregroundStyle(.secondary)
                }
            }
            .padding(8)
        }
    }

    private func bandValues(_ bands: [ComparisonResult.Band]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 12)],
                  alignment: .leading, spacing: 12) {
            ForEach(bands) { band in
                VStack(alignment: .leading, spacing: 2) {
                    Text(band.rangeLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(number(band.change, "dB", signed: true, digits: 2))
                        .font(.callout.weight(.semibold).monospacedDigit())
                    if band.timeSpread.isFinite {
                        Text("Spread \(number(band.timeSpread, "dB", digits: 2))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
            }
        }
        .textSelection(.enabled)
        .padding(.vertical, 4)
    }

    private func spectrumDomain(_ report: ComparisonResult.Aligned) -> ClosedRange<Double> {
        let values = report.bands.map(\.change).filter(\.isFinite)
        let minimum = min(-1, (values.min() ?? 0) * 1.10)
        let maximum = max(1, (values.max() ?? 0) * 1.10)
        return minimum...maximum
    }

    private func stereo(_ report: ComparisonResult.Aligned) -> some View {
        GroupBox("Stereo · Aligned audio") {
            VStack(alignment: .leading, spacing: 8) {
                Grid(alignment: .trailing, horizontalSpacing: 24, verticalSpacing: 9) {
                    tableHeader()
                    Divider().gridCellUnsizedAxes(.horizontal)
                    metric("Side relative to mid", report.originalWidth, report.masteredWidth, unit: "dB")
                    metric("Left / right correlation", report.originalStereoCorrelation,
                           report.masteredStereoCorrelation, digits: 2)
                }
                if !report.originalWidth.isFinite || !report.masteredWidth.isFinite {
                    Text("Stereo readings are available for stereo audio with signal.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func number(_ value: Double, _ unit: String, signed: Bool = false, digits: Int = 1) -> String {
        guard value.isFinite else { return "—" }
        let rounded = abs(value) < 0.5 * pow(10, -Double(digits)) ? 0 : value
        let text = rounded.formatted(.number.precision(.fractionLength(digits)))
        let sign = signed && rounded > 0 ? "+" : ""
        return unit.isEmpty ? sign + text : sign + text + " " + unit
    }
}
