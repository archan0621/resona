#include "MasteringInternal.hpp"

#include <ebur128.h>

namespace {
constexpr auto missing = std::numeric_limits<double>::quiet_NaN();

void destroyMeter(ebur128_state* meter)
{
    ebur128_destroy(&meter);
}

}

ResonaLoudness measureMasteringLoudness(const juce::AudioBuffer<float>& audio, int rate)
{
    const auto channels = static_cast<unsigned int>(audio.getNumChannels());
    const int mode = EBUR128_MODE_I | EBUR128_MODE_LRA | EBUR128_MODE_TRUE_PEAK;
    std::unique_ptr<ebur128_state, decltype(&destroyMeter)> meter(
        ebur128_init(channels, static_cast<unsigned long>(rate), mode), destroyMeter);
    ResonaLoudness result{missing, missing, missing, missing};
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

    double peak = 0, samplePeak = 0;
    for (unsigned int ch = 0; ch < channels; ++ch) {
        double channelPeak = 0;
        if (ebur128_true_peak(meter.get(), ch, &channelPeak) == EBUR128_SUCCESS)
            peak = std::max(peak, channelPeak);
        if (ebur128_sample_peak(meter.get(), ch, &channelPeak) == EBUR128_SUCCESS)
            samplePeak = std::max(samplePeak, channelPeak);
    }
    if (peak > 0)
        result.truePeak = 20 * std::log10(peak);
    if (samplePeak > 0)
        result.samplePeak = 20 * std::log10(samplePeak);
    return result;
}
