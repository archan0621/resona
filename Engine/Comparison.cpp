#include "Comparison.hpp"
#include "Alignment.hpp"
#include "PresetFit.hpp"
#include "WavReaderInternal.hpp"

#include <Accelerate/Accelerate.h>
#include <juce_dsp/juce_dsp.h>
#include <numeric>

namespace {
constexpr auto missing = std::numeric_limits<double>::quiet_NaN();
constexpr int maximumFrames = 48'000'000;

double powerDb(double power)
{
    return 10 * std::log10(std::max(1e-16, power));
}

struct SignalStats {
    double power{};
    double peak{};
};

SignalStats signalStats(const juce::AudioBuffer<float>& audio, int start, int count)
{
    SignalStats stats;
    for (int ch = 0; ch < audio.getNumChannels(); ++ch) {
        const auto* samples = audio.getReadPointer(ch, start);
        float energy = 0;
        float peak = 0;
        vDSP_svesq(samples, 1, &energy, static_cast<vDSP_Length>(count));
        vDSP_maxmgv(samples, 1, &peak, static_cast<vDSP_Length>(count));
        stats.power += energy;
        stats.peak = std::max(stats.peak, static_cast<double>(peak));
    }
    stats.power /= static_cast<double>(count) * audio.getNumChannels();
    return stats;
}

juce::AudioBuffer<float> upsample(const juce::AudioBuffer<float>& audio, int inputRate, int outputRate)
{
    constexpr int taps = 64;
    constexpr int phases = 1024;
    constexpr int center = taps / 2 - 1;
    constexpr double pi = juce::MathConstants<double>::pi;
    static const auto coefficients = [] {
        std::array<std::array<float, taps>, phases + 1> table{};
        for (int phase = 0; phase <= phases; ++phase) {
            double sum = 0;
            for (int tap = 0; tap < taps; ++tap) {
                const auto x = tap - center - static_cast<double>(phase) / phases;
                const auto sinc = x == 0 ? 1.0 : std::sin(pi * x) / (pi * x);
                const auto window = 0.5 + 0.5 * std::cos(2 * pi * x / taps);
                table[phase][tap] = static_cast<float>(sinc * window);
                sum += table[phase][tap];
            }
            for (auto& gain : table[phase])
                gain = static_cast<float>(gain / sum);
        }
        return table;
    }();

    const int frames = audio.getNumSamples();
    const int outputFrames = static_cast<int>(std::llround(static_cast<double>(frames) * outputRate / inputRate));
    juce::AudioBuffer<float> output(audio.getNumChannels(), outputFrames);
    for (int ch = 0; ch < audio.getNumChannels(); ++ch) {
        const auto* source = audio.getReadPointer(ch);
        auto* destination = output.getWritePointer(ch);
        for (int frame = 0; frame < outputFrames; ++frame) {
            // Integer phase arithmetic avoids a cumulative drift in long WAVs.
            const auto position = static_cast<int64_t>(frame) * inputRate;
            const auto phase = ((position % outputRate) * phases + outputRate / 2) / outputRate;
            const auto first = static_cast<int>(position / outputRate) - center;
            const int begin = std::max(0, -first);
            const int end = std::min(taps, frames - first);
            vDSP_dotpr(source + (first + begin), 1, coefficients[phase].data() + begin, 1,
                       destination + frame, static_cast<vDSP_Length>(end - begin));
        }
    }
    return output;
}

void measureStereo(const juce::AudioBuffer<float>& audio, int start, int count, double& width, double& correlation)
{
    width = correlation = missing;
    if (audio.getNumChannels() != 2)
        return;

    const auto* left = audio.getReadPointer(0, start);
    const auto* right = audio.getReadPointer(1, start);
    float leftEnergy = 0, rightEnergy = 0, cross = 0;
    const auto length = static_cast<vDSP_Length>(count);
    vDSP_svesq(left, 1, &leftEnergy, length);
    vDSP_svesq(right, 1, &rightEnergy, length);
    vDSP_dotpr(left, 1, right, 1, &cross, length);
    const double total = static_cast<double>(leftEnergy) + rightEnergy;
    const double mid = (total + 2.0 * cross) / (4.0 * count);
    const double side = (total - 2.0 * cross) / (4.0 * count);
    if (total > 0)
        width = powerDb(side) - powerDb(mid);

    if (leftEnergy > 0 && rightEnergy > 0)
        correlation = std::clamp(cross / std::sqrt(static_cast<double>(leftEnergy) * rightEnergy), -1.0, 1.0);
}

void measureDynamics(ResonaComparison& result, const juce::AudioBuffer<float>& original,
                     const juce::AudioBuffer<float>& mastered, Alignment alignment, int rate)
{
    const auto a = signalStats(original, alignment.originalStart, alignment.count);
    const auto b = signalStats(mastered, alignment.masteredStart, alignment.count);
    result.rmsChange = powerDb(b.power) - powerDb(a.power);
    result.crestChange = powerDb(b.peak * b.peak) - powerDb(a.peak * a.peak) - result.rmsChange;
    const int step = std::max(rate / 2, (alignment.count + 599) / 600);
    std::vector<ResonaLevelPoint> active;
    for (int i = 0; i < alignment.count; i += step) {
        const int count = std::min(step, alignment.count - i);
        const auto originalWindow = signalStats(original, alignment.originalStart + i, count);
        const auto point = ResonaLevelPoint{
            (alignment.originalStart + i + count * 0.5) / rate,
            powerDb(originalWindow.power),
            powerDb(signalStats(mastered, alignment.masteredStart + i, count).power)
        };
        result.levels.push_back(point);
        if (count >= step / 2 && point.original >= std::max(-80.0, powerDb(a.power) - 35))
            active.push_back(point);
    }

    result.loudVsQuietGain = missing;
    if (active.size() < 6)
        return;

    std::sort(active.begin(), active.end(), [](const auto& lhs, const auto& rhs) { return lhs.original < rhs.original; });
    const size_t group = active.size() / 3;

    double total = 0;
    for (size_t i = 0; i < group; ++i) {
        const auto& quiet = active[i];
        const auto& loud = active[active.size() - i - 1];
        total += (loud.mastered - loud.original) - (quiet.mastered - quiet.original);
    }
    result.loudVsQuietGain = total / group;
}

struct BandPowers {
    std::vector<double> average;
    std::vector<std::vector<double>> windows;
};

BandPowers bandPower(const juce::AudioBuffer<float>& audio, int start, int count,
                      const std::vector<double>& edges, int rate, bool trackVariation)
{
    constexpr int order = 13;
    constexpr int size = 1 << order;
    const juce::dsp::FFT fft(order);
    const juce::dsp::WindowingFunction<float> window(size, juce::dsp::WindowingFunction<float>::hann);
    std::vector<float> samples(2 * size);
    const size_t bandCount = edges.size() - 1;
    BandPowers result;
    result.average.resize(bandCount);
    std::vector<double> power(bandCount);
    std::vector<size_t> binBand(size / 2 + 1, bandCount);
    for (size_t bin = 1; bin < binBand.size(); ++bin) {
        const auto hz = static_cast<double>(bin) * rate / size;
        const auto end = std::upper_bound(edges.begin(), edges.end(), hz);
        if (end != edges.begin() && end != edges.end())
            binBand[bin] = static_cast<size_t>(end - edges.begin() - 1);
    }

    const int step = std::max(size / 2, (count + 1999) / 2000);
    int windows = 0;
    for (int offset = 0; offset + size <= count; offset += step) {
        std::fill(power.begin(), power.end(), 0);
        for (int ch = 0; ch < audio.getNumChannels(); ++ch) {
            std::fill(samples.begin(), samples.end(), 0);
            std::copy_n(audio.getReadPointer(ch, start + offset), size, samples.begin());
            window.multiplyWithWindowingTable(samples.data(), size);
            fft.performFrequencyOnlyForwardTransform(samples.data(), true);
            for (size_t bin = 1; bin < binBand.size(); ++bin) {
                if (binBand[bin] < bandCount)
                    power[binBand[bin]] += static_cast<double>(samples[bin]) * samples[bin];
            }
        }
        for (size_t i = 0; i < bandCount; ++i) {
            power[i] /= audio.getNumChannels();
            result.average[i] += power[i];
        }
        if (trackVariation)
            result.windows.push_back(power);
        ++windows;
    }
    for (auto& value : result.average)
        value /= std::max(1, windows);
    return result;
}

void measureSpectrum(ResonaComparison& result, const juce::AudioBuffer<float>& original,
                     const juce::AudioBuffer<float>& mastered, Alignment alignment, int rate, int lowerRate,
                     bool trackVariation)
{
    // shortcut: Skip band estimates on sub-window overlaps until short-clip support is needed.
    if (alignment.count < (1 << 13))
        return;

    std::vector<double> edges{20, 40, 80, 160, 315, 630, 1250, 2500, 5000, 10000, 20000};
    const double cutoff = lowerRate * 0.5;
    if (cutoff < edges.back()) {
        edges.erase(std::lower_bound(edges.begin(), edges.end(), cutoff), edges.end());
        edges.push_back(cutoff);
    }

    const auto a = bandPower(original, alignment.originalStart, alignment.count, edges, rate, trackVariation);
    const auto b = bandPower(mastered, alignment.masteredStart, alignment.count, edges, rate, trackVariation);
    const double floorA = *std::max_element(a.average.begin(), a.average.end()) * 1e-7;
    const double floorB = *std::max_element(b.average.begin(), b.average.end()) * 1e-7;
    std::vector<std::vector<double>> localChanges(a.average.size());
    for (size_t frame = 0; frame < a.windows.size(); ++frame) {
        const auto& x = a.windows[frame];
        const auto& y = b.windows[frame];
        const auto gain = powerDb(std::accumulate(y.begin(), y.end(), 0.0))
                        - powerDb(std::accumulate(x.begin(), x.end(), 0.0));
        for (size_t i = 0; i < x.size(); ++i) {
            if (x[i] > floorA && y[i] > floorB)
                localChanges[i].push_back(powerDb(y[i]) - powerDb(x[i]) - gain);
        }
    }
    for (size_t i = 0; i < a.average.size(); ++i) {
        double change = missing;
        if (a.average[i] > floorA || b.average[i] > floorB)
            change = powerDb(b.average[i]) - powerDb(a.average[i]) - result.rmsChange;
        double spread = missing;
        auto& local = localChanges[i];
        if (local.size() >= 8) {
            std::sort(local.begin(), local.end());
            spread = local[(local.size() - 1) * 9 / 10] - local[(local.size() - 1) / 10];
        }
        result.bands.push_back({edges[i], edges[i + 1], change, a.average[i], spread});
    }
}

ResonaPresetCheck checkPreset(juce::AudioBuffer<float> original, const juce::AudioBuffer<float>& reference,
                              const std::vector<LevelWindow>& originalLevels, const std::vector<LevelWindow>& referenceLevels,
                              Alignment alignment, int nativeRate, int analysisRate, int lowerRate,
                              const ResonaMasteringSettings& settings)
{
    applyMastering(original, nativeRate, settings);
    ResonaPresetCheck check{
        .available = true, .rendered = measureMasteringLoudness(original, nativeRate),
        .quietError = missing, .loudError = missing, .meanBandError = missing, .maxBandError = missing,
        .referenceStereoWidth = missing, .renderedStereoWidth = missing,
        .shortPeakError = missing, .shortStereoError = missing
    };
    if (nativeRate != analysisRate)
        original = upsample(original, nativeRate, analysisRate);

    alignment.count = std::min(alignment.count, original.getNumSamples() - alignment.originalStart);
    if (alignment.count <= 0)
        return check;

    const auto rendered = measureLevelWindows(original, analysisRate, alignment.originalStart, alignment.count);
    const auto loudest = std::max_element(originalLevels.begin(), originalLevels.end(),
        [](const auto& a, const auto& b) { return a.inputDb < b.inputDb; })->inputDb;
    std::vector<std::pair<double, double>> residuals;
    const size_t windows = std::min({originalLevels.size(), referenceLevels.size(), rendered.size()});
    double peakSum = 0, stereoSum = 0;
    size_t peakWindows = 0, stereoWindows = 0;
    for (size_t i = 0; i < windows; ++i) {
        if (originalLevels[i].inputDb >= std::max(-80.0, loudest - 45)
            && referenceLevels[i].inputDb >= -80) {
            residuals.emplace_back(originalLevels[i].inputDb, rendered[i].inputDb - referenceLevels[i].inputDb);
            if (referenceLevels[i].peakDb >= std::max(-80.0, loudest - 45)) {
                peakSum += std::abs(rendered[i].peakDb - referenceLevels[i].peakDb);
                ++peakWindows;
                if (std::isfinite(rendered[i].stereoWidthDb) && std::isfinite(referenceLevels[i].stereoWidthDb)) {
                    stereoSum += std::abs(rendered[i].stereoWidthDb - referenceLevels[i].stereoWidthDb);
                    ++stereoWindows;
                }
            }
        }
    }
    if (peakWindows > 0)
        check.shortPeakError = peakSum / peakWindows;
    if (stereoWindows > 0)
        check.shortStereoError = stereoSum / stereoWindows;
    if (residuals.size() >= 6) {
        std::sort(residuals.begin(), residuals.end());
        const size_t group = residuals.size() / 3;
        std::vector<double> quietErrors, loudErrors;
        for (size_t i = 0; i < group; ++i) {
            quietErrors.push_back(residuals[i].second);
            loudErrors.push_back(residuals[residuals.size() - 1 - i].second);
        }
        std::sort(quietErrors.begin(), quietErrors.end());
        std::sort(loudErrors.begin(), loudErrors.end());
        check.quietError = (quietErrors[(group - 1) / 2] + quietErrors[group / 2]) / 2;
        check.loudError = (loudErrors[(group - 1) / 2] + loudErrors[group / 2]) / 2;
    }

    ResonaComparison difference;
    const auto renderedStats = signalStats(original, alignment.originalStart, alignment.count);
    const auto referenceStats = signalStats(reference, alignment.masteredStart, alignment.count);
    difference.rmsChange = powerDb(renderedStats.power) - powerDb(referenceStats.power);
    const Alignment reversed{alignment.masteredStart, alignment.originalStart,
                             alignment.count, alignment.correlation};
    measureSpectrum(difference, reference, original, reversed, analysisRate, lowerRate, false);
    double sum = 0, maximum = 0;
    size_t bands = 0;
    for (const auto& band : difference.bands) {
        if (std::isfinite(band.change)) {
            const double error = std::abs(band.change);
            sum += error;
            maximum = std::max(maximum, error);
            ++bands;
        }
    }
    if (bands > 0) {
        check.meanBandError = sum / bands;
        check.maxBandError = maximum;
    }
    check.bands = std::move(difference.bands);
    double unusedCorrelation;
    measureStereo(reference, alignment.masteredStart, alignment.count, check.referenceStereoWidth, unusedCorrelation);
    measureStereo(original, alignment.originalStart, alignment.count, check.renderedStereoWidth, unusedCorrelation);
    return check;
}
}

ResonaComparison resonaCompareWavs(const char* originalPath, const char* masteredPath)
{
    ResonaComparison result;
    const auto original = openWav(originalPath);
    const auto mastered = openWav(masteredPath);
    if (!original || !mastered) {
        result.error = !original ? "Couldn’t read the original WAV." : "Couldn’t read the mastered WAV.";
        return result;
    }

    const auto valid = [](const auto& reader) {
        return reader.numChannels <= 2 && reader.sampleRate >= 8'000 && reader.sampleRate <= 192'000;
    };
    if (!valid(*original) || !valid(*mastered)) {
        result.error = "Choose mono or stereo WAVs with sample rates from 8 to 192 kHz.";
        return result;
    }

    const auto rate = juce::roundToInt(std::max(original->sampleRate, mastered->sampleRate));
    const double duration = original->lengthInSamples / original->sampleRate
                          + mastered->lengthInSamples / mastered->sampleRate;
    if (duration * rate > maximumFrames) {
        result.error = "This pair is too long at its sample rate. Compare shorter WAVs.";
        return result;
    }

    juce::AudioBuffer<float> a, b;
    if (!readWavSamples(*original, a) || !readWavSamples(*mastered, b)) {
        result.error = "Couldn’t decode the audio samples in one of the WAVs.";
        return result;
    }

    const int sourceRate = juce::roundToInt(original->sampleRate);
    const int referenceRate = juce::roundToInt(mastered->sampleRate);
    const int lowerRate = std::min(sourceRate, referenceRate);
    result.originalLoudness = measureMasteringLoudness(a, sourceRate);
    result.masteredLoudness = measureMasteringLoudness(b, referenceRate);

    juce::AudioBuffer<float> nativeOriginal;
    if (sourceRate != rate) {
        nativeOriginal = std::move(a);
        a = upsample(nativeOriginal, sourceRate, rate);
    }
    if (referenceRate != rate)
        b = upsample(b, referenceRate, rate);
    const auto alignment = alignAudio(a, b, rate);
    if (alignment.count == 0) {
        result.alignmentIssue = "Resona couldn’t find a consistent timing offset. Only whole-file loudness is shown.";
        return result;
    }

    result.offsetSeconds = static_cast<double>(alignment.masteredStart - alignment.originalStart) / rate;
    result.overlapSeconds = static_cast<double>(alignment.count) / rate;
    result.correlation = alignment.correlation;
    measureDynamics(result, a, b, alignment, rate);
    measureStereo(a, alignment.originalStart, alignment.count, result.originalWidth, result.originalStereoCorrelation);
    measureStereo(b, alignment.masteredStart, alignment.count, result.masteredWidth, result.masteredStereoCorrelation);
    measureSpectrum(result, a, b, alignment, rate, lowerRate, true);
    const auto originalLevels = measureLevelWindows(a, rate, alignment.originalStart, alignment.count);
    const auto referenceLevels = measureLevelWindows(b, rate, alignment.masteredStart, alignment.count);
    fitMasteringPreset(result, sourceRate, originalLevels, referenceLevels);
    if (result.hasPreset) {
        if (sourceRate == rate)
            nativeOriginal = std::move(a);
        else
            a = juce::AudioBuffer<float>();
        result.presetCheck = checkPreset(std::move(nativeOriginal), b, originalLevels, referenceLevels,
                                         alignment, sourceRate, rate, lowerRate, result.preset);
    }
    return result;
}
