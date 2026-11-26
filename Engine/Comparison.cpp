#include "Comparison.hpp"
#include "Alignment.hpp"
#include "WavReaderInternal.hpp"

#include <Accelerate/Accelerate.h>
#include <ebur128.h>
#include <juce_dsp/juce_dsp.h>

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

void destroyMeter(ebur128_state* meter)
{
    ebur128_destroy(&meter);
}

ResonaLoudness measureLoudness(const juce::AudioBuffer<float>& audio, int rate)
{
    const auto channels = static_cast<unsigned int>(audio.getNumChannels());
    const int mode = EBUR128_MODE_I | EBUR128_MODE_LRA | EBUR128_MODE_TRUE_PEAK;
    std::unique_ptr<ebur128_state, decltype(&destroyMeter)> meter(
        ebur128_init(channels, static_cast<unsigned long>(rate), mode), destroyMeter);
    ResonaLoudness result{missing, missing, missing};
    if (!meter)
        return result;

    constexpr int block = 4096;
    std::vector<float> interleaved(block * channels);
    const auto* left = audio.getReadPointer(0);
    const auto* right = audio.getReadPointer(static_cast<int>(channels) - 1);
    for (int start = 0; start < audio.getNumSamples(); start += block) {
        const int count = std::min(block, audio.getNumSamples() - start);
        if (channels == 2)
            for (int i = 0; i < count; ++i) {
                interleaved[2 * i] = left[start + i];
                interleaved[2 * i + 1] = right[start + i];
            }

        if (ebur128_add_frames_float(meter.get(), channels == 1 ? left + start : interleaved.data(), count)
            != EBUR128_SUCCESS)
            return result;
    }

    ebur128_loudness_global(meter.get(), &result.integrated);
    if (audio.getNumSamples() >= 3 * rate && std::isfinite(result.integrated))
        ebur128_loudness_range(meter.get(), &result.range);

    double peak = 0;
    for (unsigned int ch = 0; ch < channels; ++ch) {
        double channelPeak = 0;
        if (ebur128_true_peak(meter.get(), ch, &channelPeak) == EBUR128_SUCCESS)
            peak = std::max(peak, channelPeak);
    }
    if (peak > 0)
        result.truePeak = 20 * std::log10(peak);
    return result;
}

bool readSamples(juce::AudioFormatReader& reader, juce::AudioBuffer<float>& audio)
{
    audio.setSize(static_cast<int>(reader.numChannels), static_cast<int>(reader.lengthInSamples));
    if (!reader.read(audio.getArrayOfWritePointers(), audio.getNumChannels(), 0, audio.getNumSamples()))
        return false;

    if (reader.usesFloatingPointData) {
        for (int ch = 0; ch < audio.getNumChannels(); ++ch) {
            const auto* samples = audio.getReadPointer(ch);
            if (!std::all_of(samples, samples + audio.getNumSamples(),
                             [](float sample) { return std::isfinite(sample) && std::abs(sample) <= 1e6f; }))
                return false;
        }
    }
    return true;
}

void upsample(juce::AudioBuffer<float>& audio, int inputRate, int outputRate)
{
    if (inputRate == outputRate)
        return;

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
    audio = std::move(output);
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
        const auto point = ResonaLevelPoint{
            (alignment.originalStart + i + count * 0.5) / rate,
            powerDb(signalStats(original, alignment.originalStart + i, count).power),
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
    if (active[active.size() - group].original - active[group - 1].original < 3)
        return;

    double total = 0;
    for (size_t i = 0; i < group; ++i) {
        const auto& quiet = active[i];
        const auto& loud = active[active.size() - i - 1];
        total += (loud.mastered - loud.original) - (quiet.mastered - quiet.original);
    }
    result.loudVsQuietGain = total / group;
}

std::vector<double> bandPower(const juce::AudioBuffer<float>& audio, int start, int count,
                              const std::vector<double>& edges, int rate)
{
    constexpr int order = 13;
    constexpr int size = 1 << order;
    const juce::dsp::FFT fft(order);
    const juce::dsp::WindowingFunction<float> window(size, juce::dsp::WindowingFunction<float>::hann);
    std::vector<float> samples(2 * size);
    std::vector<double> bands(edges.size() - 1);
    std::vector<size_t> binBand(size / 2 + 1, bands.size());
    for (size_t bin = 1; bin < binBand.size(); ++bin) {
        const auto hz = static_cast<double>(bin) * rate / size;
        const auto end = std::upper_bound(edges.begin(), edges.end(), hz);
        if (end != edges.begin() && end != edges.end())
            binBand[bin] = static_cast<size_t>(end - edges.begin() - 1);
    }

    const int step = std::max(size / 2, (count + 1999) / 2000);
    int frames = 0;
    for (int offset = 0; offset + size <= count; offset += step) {
        for (int ch = 0; ch < audio.getNumChannels(); ++ch) {
            std::fill(samples.begin(), samples.end(), 0);
            std::copy_n(audio.getReadPointer(ch, start + offset), size, samples.begin());
            window.multiplyWithWindowingTable(samples.data(), size);
            fft.performFrequencyOnlyForwardTransform(samples.data(), true);
            for (size_t bin = 1; bin < binBand.size(); ++bin) {
                if (binBand[bin] < bands.size())
                    bands[binBand[bin]] += static_cast<double>(samples[bin]) * samples[bin];
            }
            ++frames;
        }
    }
    for (auto& value : bands)
        value /= std::max(1, frames);
    return bands;
}

void measureSpectrum(ResonaComparison& result, const juce::AudioBuffer<float>& original,
                     const juce::AudioBuffer<float>& mastered, Alignment alignment, int rate, int lowerRate)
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

    const auto a = bandPower(original, alignment.originalStart, alignment.count, edges, rate);
    const auto b = bandPower(mastered, alignment.masteredStart, alignment.count, edges, rate);
    const double floorA = *std::max_element(a.begin(), a.end()) * 1e-7;
    const double floorB = *std::max_element(b.begin(), b.end()) * 1e-7;
    for (size_t i = 0; i < a.size(); ++i) {
        double change = missing;
        if (a[i] > floorA || b[i] > floorB)
            change = powerDb(b[i]) - powerDb(a[i]) - result.rmsChange;
        result.bands.push_back({edges[i], edges[i + 1], change});
    }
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
    if (!readSamples(*original, a) || !readSamples(*mastered, b)) {
        result.error = "Couldn’t decode the audio samples in one of the WAVs.";
        return result;
    }

    result.originalLoudness = measureLoudness(a, juce::roundToInt(original->sampleRate));
    result.masteredLoudness = measureLoudness(b, juce::roundToInt(mastered->sampleRate));

    upsample(a, juce::roundToInt(original->sampleRate), rate);
    upsample(b, juce::roundToInt(mastered->sampleRate), rate);
    const auto alignment = alignAudio(a, b, rate);
    if (alignment.count == 0) {
        result.alignmentIssue = "These WAVs couldn’t be aligned reliably. Use two renders of the same mix.";
        return result;
    }

    result.offsetSeconds = static_cast<double>(alignment.masteredStart - alignment.originalStart) / rate;
    result.overlapSeconds = static_cast<double>(alignment.count) / rate;
    result.correlation = alignment.correlation;
    measureDynamics(result, a, b, alignment, rate);
    measureStereo(a, alignment.originalStart, alignment.count, result.originalWidth, result.originalStereoCorrelation);
    measureStereo(b, alignment.masteredStart, alignment.count, result.masteredWidth, result.masteredStereoCorrelation);
    measureSpectrum(result, a, b, alignment, rate, juce::roundToInt(std::min(original->sampleRate, mastered->sampleRate)));
    return result;
}
