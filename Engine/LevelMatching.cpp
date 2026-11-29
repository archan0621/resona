#include "MasteringInternal.hpp"

#include <Accelerate/Accelerate.h>

namespace {
double powerDb(double power)
{
    return 10 * std::log10(std::max(1e-16, power));
}

double curveGain(const std::vector<ResonaGainPoint>& curve, double level)
{
    const auto next = std::upper_bound(curve.begin(), curve.end(), level,
        [](double value, const auto& point) { return value < point.levelDb; });
    if (next == curve.begin())
        return next->gainDb;
    if (next == curve.end())
        return curve.back().gainDb;

    const auto& previous = *(next - 1);
    const auto proportion = (level - previous.levelDb) / (next->levelDb - previous.levelDb);
    return std::lerp(previous.gainDb, next->gainDb, proportion);
}
}

std::vector<LevelWindow> measureLevelWindows(const juce::AudioBuffer<float>& audio,
                                            int sampleRate, int start, int count)
{
    if (count <= 0)
        return {};

    const int step = juce::roundToInt(sampleRate * 0.020);
    const int channels = audio.getNumChannels();
    std::vector<double> powers;
    powers.reserve(static_cast<size_t>((count + step - 1) / step));
    std::vector<LevelWindow> windows;
    windows.reserve(powers.capacity());
    for (int offset = 0; offset < count; offset += step) {
        const int frames = std::min(step, count - offset);
        double power = 0;
        float peak = 0;
        for (int channel = 0; channel < channels; ++channel) {
            const auto* samples = audio.getReadPointer(channel, start + offset);
            float energy = 0, channelPeak = 0;
            vDSP_svesq(samples, 1, &energy, static_cast<vDSP_Length>(frames));
            vDSP_maxmgv(samples, 1, &channelPeak, static_cast<vDSP_Length>(frames));
            power += energy;
            peak = std::max(peak, channelPeak);
        }
        double width = std::numeric_limits<double>::quiet_NaN();
        if (channels == 2 && power > 0) {
            float cross = 0;
            vDSP_dotpr(audio.getReadPointer(0, start + offset), 1,
                       audio.getReadPointer(1, start + offset), 1, &cross, static_cast<vDSP_Length>(frames));
            width = powerDb((power - 2.0 * cross) / (4 * frames)) - powerDb((power + 2.0 * cross) / (4 * frames));
        }
        powers.push_back(power / (frames * channels));
        windows.push_back({powerDb(powers.back()), 0, powerDb(static_cast<double>(peak) * peak), width});
    }

    // Five consecutive 20 ms powers give a centered 100 ms detector.
    const auto size = static_cast<int>(powers.size());
    for (int i = 0; i < size; ++i) {
        const int first = std::max(0, i - 2);
        const int last = std::min(size, i + 3);
        double sum = 0;
        int frames = 0;
        for (int j = first; j < last; ++j) {
            const int block = std::min(step, count - j * step);
            sum += powers[j] * block;
            frames += block;
        }
        windows[i].inputDb = powerDb(sum / frames);
    }
    return windows;
}

std::vector<double> smoothedCurveGains(const std::vector<LevelWindow>& windows,
                                       const ResonaMasteringSettings& settings)
{
    if (settings.gainCurve.empty() || windows.empty())
        return {};

    const double attack = std::exp(-20 / settings.attackMs);
    const double release = std::exp(-20 / settings.releaseMs);
    double gain = curveGain(settings.gainCurve, windows.front().inputDb);
    std::vector<double> output;
    output.reserve(windows.size());
    for (const auto& window : windows) {
        const auto target = curveGain(settings.gainCurve, window.inputDb);
        const auto time = target < gain ? attack : release;
        gain = target + (gain - target) * time;
        output.push_back(gain);
    }
    return output;
}
