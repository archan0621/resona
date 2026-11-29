#include "Mastering.hpp"
#include "MasteringInternal.hpp"
#include "WavReaderInternal.hpp"

#include <deque>
#include <juce_dsp/juce_dsp.h>

namespace {
float gainFor(double db)
{
    return static_cast<float>(std::pow(10.0, db / 20.0));
}

float peakAt(const juce::AudioBuffer<float>& audio, int frame)
{
    float peak = std::abs(audio.getSample(0, frame));
    if (audio.getNumChannels() == 2)
        peak = std::max(peak, std::abs(audio.getSample(1, frame)));
    return peak;
}

void applyFilter(juce::AudioBuffer<float>& audio, MasteringEQ::Ptr coefficients)
{
    for (int channel = 0; channel < audio.getNumChannels(); ++channel) {
        juce::dsp::IIR::Filter<float> filter(coefficients);
        auto* samples = audio.getWritePointer(channel);
        for (int frame = 0; frame < audio.getNumSamples(); ++frame)
            samples[frame] = filter.processSample(samples[frame]);
    }
}

void applyEqualizer(juce::AudioBuffer<float>& audio, double rate, const ResonaMasteringSettings& settings)
{
    for (const auto& filter : masteringEQ(rate, settings)) {
        if (filter)
            applyFilter(audio, filter);
    }
}

void applyCompressor(juce::AudioBuffer<float>& audio, double rate, const ResonaMasteringSettings& settings)
{
    if (settings.ratio == 1)
        return;

    juce::dsp::BallisticsFilter<float> detector;
    detector.prepare({rate, 1, 1});
    detector.setAttackTime(static_cast<float>(settings.attackMs));
    detector.setReleaseTime(static_cast<float>(settings.releaseMs));
    const float threshold = gainFor(settings.threshold);
    const float exponent = static_cast<float>(1.0 / settings.ratio - 1.0);

    for (int frame = 0; frame < audio.getNumSamples(); ++frame) {
        const float envelope = detector.processSample(0, peakAt(audio, frame));
        if (envelope > threshold) {
            const float gain = std::pow(envelope / threshold, exponent);
            for (int channel = 0; channel < audio.getNumChannels(); ++channel)
                audio.getWritePointer(channel)[frame] *= gain;
        }
    }
}

double applyLimiter(juce::AudioBuffer<float>& audio, double rate, float ceiling)
{
    const int lookahead = std::max(1, juce::roundToInt(rate * 0.005));
    const float release = static_cast<float>(std::exp(-1.0 / (rate * 0.080)));
    const int frames = audio.getNumSamples();
    std::deque<std::pair<int, float>> peaks;
    int scanned = 0;
    float gain = 1;
    float smallestGain = 1;

    for (int frame = 0; frame < frames; ++frame) {
        if (!peaks.empty() && peaks.front().first < frame)
            peaks.pop_front();

        // Keep the maximum upcoming sample for both channels without rescanning each window.
        const int end = std::min(frames, frame + lookahead + 1);
        while (scanned < end) {
            const float peak = peakAt(audio, scanned);
            while (!peaks.empty() && peaks.back().second <= peak)
                peaks.pop_back();
            peaks.emplace_back(scanned++, peak);
        }

        const float peak = peaks.front().second;
        const float limit = peak > ceiling ? ceiling / peak : 1.0f;
        gain = limit <= gain ? limit : limit + (gain - limit) * release;
        smallestGain = std::min(gain, smallestGain);
        for (int channel = 0; channel < audio.getNumChannels(); ++channel)
            audio.getWritePointer(channel)[frame] *= gain;
    }
    return -20 * std::log10(smallestGain);
}

void applyStereoWidth(juce::AudioBuffer<float>& audio, double width)
{
    if (width == 100 || audio.getNumChannels() != 2)
        return;

    auto* left = audio.getWritePointer(0);
    auto* right = audio.getWritePointer(1);
    const auto scale = static_cast<float>(width / 200);
    for (int frame = 0; frame < audio.getNumSamples(); ++frame) {
        const float mid = (left[frame] + right[frame]) * 0.5f;
        const float side = (left[frame] - right[frame]) * scale;
        left[frame] = mid + side;
        right[frame] = mid - side;
    }
}
}

std::array<MasteringEQ::Ptr, 3> masteringEQ(double rate, const ResonaMasteringSettings& settings)
{
    constexpr float shelfQ = 0.70710678f;
    return {
        settings.lowGain != 0 ? MasteringEQ::makeLowShelf(
            rate, static_cast<float>(settings.lowFrequency), shelfQ, gainFor(settings.lowGain)) : nullptr,
        settings.midGain != 0 ? MasteringEQ::makePeakFilter(
            rate, static_cast<float>(settings.midFrequency), static_cast<float>(settings.midQ), gainFor(settings.midGain)) : nullptr,
        settings.highGain != 0 ? MasteringEQ::makeHighShelf(
            rate, static_cast<float>(settings.highFrequency), shelfQ, gainFor(settings.highGain)) : nullptr
    };
}

void applyMasteringBody(juce::AudioBuffer<float>& audio, double rate, const ResonaMasteringSettings& settings)
{
    const juce::ScopedNoDenormals noDenormals;
    std::vector<double> gains;
    if (!settings.gainCurve.empty()) {
        const auto windows = measureLevelWindows(audio, juce::roundToInt(rate), 0, audio.getNumSamples());
        gains = smoothedCurveGains(windows, settings);
    }

    applyEqualizer(audio, rate, settings);
    applyCompressor(audio, rate, settings);
    applyStereoWidth(audio, settings.stereoWidth);
    const int step = juce::roundToInt(rate * 0.020);
    for (size_t i = 0; i < gains.size(); ++i) {
        const int offset = static_cast<int>(i) * step;
        const int frames = std::min(step, audio.getNumSamples() - offset);
        const double previous = i == 0 ? gains[i] : gains[i - 1];
        const double next = i + 1 == gains.size() ? gains[i] : gains[i + 1];
        const float startGain = gainFor((previous + gains[i]) / 2);
        const float endGain = gainFor((gains[i] + next) / 2);
        audio.applyGainRamp(offset, frames, startGain, endGain);
    }
}

double applyMasteringOutput(juce::AudioBuffer<float>& audio, double rate, double gain, double ceiling)
{
    audio.applyGain(gainFor(gain));
    return applyLimiter(audio, rate, gainFor(ceiling));
}

void applyMastering(juce::AudioBuffer<float>& audio, double rate, const ResonaMasteringSettings& settings)
{
    applyMasteringBody(audio, rate, settings);
    applyMasteringOutput(audio, rate, settings.outputGain, settings.ceiling);
}

std::string resonaValidateMastering(ResonaMasteringSettings settings)
{
    const auto within = [](double value, double minimum, double maximum) {
        return value >= minimum && value <= maximum;
    };

    if (!within(settings.lowFrequency, 20, 1000) || !within(settings.midFrequency, 20, 20000)
        || !within(settings.highFrequency, 1000, 20000))
        return "Use 20–1,000 Hz for Low, 20–20,000 Hz for Mid, and 1,000–20,000 Hz for High.";
    if (!within(settings.lowGain, -12, 12) || !within(settings.midGain, -12, 12)
        || !within(settings.highGain, -12, 12) || !within(settings.midQ, 0.1, 10))
        return "Use EQ gain from −12 to +12 dB and Mid Q from 0.1 to 10.";
    if (!within(settings.threshold, -60, 0) || !within(settings.ratio, 1, 20)
        || !within(settings.attackMs, 0.1, 200) || !within(settings.releaseMs, 5, 1000))
        return "Use threshold from −60 to 0 dBFS, ratio from 1 to 20, attack from 0.1 to 200 ms, and release from 5 to 1,000 ms.";
    if (!within(settings.outputGain, -24, 24) || !within(settings.ceiling, -12, -0.1))
        return "Use output gain from −24 to +24 dB and a limiter ceiling from −12 to −0.1 dBFS.";
    if (!within(settings.stereoWidth, 0, 300))
        return "Use stereo width from 0% to 300%.";
    if (settings.gainCurve.size() == 1 || settings.gainCurve.size() > 24)
        return "A level-dependent gain curve needs 2 to 24 points.";
    double previousLevel = -101;
    for (const auto& point : settings.gainCurve) {
        if (!within(point.levelDb, -100, 24) || point.levelDb <= previousLevel || !within(point.gainDb, -18, 18))
            return "The level-dependent gain curve has invalid points.";
        previousLevel = point.levelDb;
    }

    return {};
}

std::string resonaRenderMaster(const char* sourcePath, const char* outputPath,
                               ResonaMasteringSettings settings)
{
    if (auto error = resonaValidateMastering(settings); !error.empty())
        return error;

    const auto reader = openWav(sourcePath);
    if (!reader)
        return "Couldn’t read the source WAV.";
    if (reader->numChannels > 2 || reader->sampleRate < 8'000 || reader->sampleRate > 192'000)
        return "Choose a mono or stereo WAV with a sample rate from 8 to 192 kHz.";
    if (reader->lengthInSamples > 24'000'000)
        return "This WAV exceeds the 24 million sample-frame render limit.";

    const auto rate = reader->sampleRate;
    if ((settings.lowGain != 0 && settings.lowFrequency >= rate * 0.5)
        || (settings.midGain != 0 && settings.midFrequency >= rate * 0.5)
        || (settings.highGain != 0 && settings.highFrequency >= rate * 0.5))
        return "Each active EQ frequency must be below half the WAV’s sample rate.";

    juce::AudioBuffer<float> audio;
    if (!readWavSamples(*reader, audio))
        return "Couldn’t decode the samples in the source WAV.";

    applyMastering(audio, rate, settings);

    return writeMasteringWav(audio, rate, outputPath);
}

std::string writeMasteringWav(const juce::AudioBuffer<float>& audio, double rate, const char* outputPath)
{
    const juce::File output(juce::String::fromUTF8(outputPath));
    if (output.exists())
        return "Choose a new WAV file for the mastered output.";

    std::unique_ptr<juce::OutputStream> stream = output.createOutputStream();
    if (!stream)
        return "Couldn’t create the mastered WAV.";

    juce::WavAudioFormat format;
    const auto options = juce::AudioFormatWriterOptions{}
        .withSampleRate(rate)
        .withNumChannels(audio.getNumChannels())
        .withBitsPerSample(24);
    auto writer = format.createWriterFor(stream, options);

    if (writer && writer->writeFromAudioSampleBuffer(audio, 0, audio.getNumSamples()) && writer->flush())
        return {};

    writer.reset();
    stream.reset();
    output.deleteFile();
    return "Couldn’t write the mastered WAV.";
}
