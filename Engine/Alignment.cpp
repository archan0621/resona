#include "Alignment.hpp"

#include <Accelerate/Accelerate.h>
#include <juce_dsp/juce_dsp.h>

namespace {
std::vector<float> reduceWaveform(const float* samples, int count, int step)
{
    std::vector<float> result(static_cast<size_t>(count / step));
    for (size_t i = 0; i < result.size(); ++i)
        vDSP_meanv(samples + i * step, 1, &result[i], static_cast<vDSP_Length>(step));

    float mean = 0;
    vDSP_meanv(result.data(), 1, &mean, result.size());
    for (auto& value : result)
        value -= mean;
    return result;
}

std::vector<double> energyPrefix(const std::vector<float>& samples)
{
    std::vector<double> prefix(samples.size() + 1);
    for (size_t i = 0; i < samples.size(); ++i)
        prefix[i + 1] = prefix[i] + static_cast<double>(samples[i]) * samples[i];
    return prefix;
}

int commonCount(int a, int b, int lag)
{
    return std::min(a - std::max(0, -lag), b - std::max(0, lag));
}

struct Match {
    int lag{};
    double score{};
};

Match coarseMatch(const std::vector<float>& original, const std::vector<float>& mastered, int minimum)
{
    const auto aCount = static_cast<int>(original.size());
    const auto bCount = static_cast<int>(mastered.size());
    const int fftSize = juce::nextPowerOfTwo(aCount + bCount - 1);
    const juce::dsp::FFT fft(juce::roundToInt(std::log2(fftSize)));
    std::vector<float> a(2 * fftSize);
    std::vector<float> b(2 * fftSize);
    std::copy(original.begin(), original.end(), a.begin());
    std::copy(mastered.begin(), mastered.end(), b.begin());
    fft.performRealOnlyForwardTransform(a.data(), true);
    fft.performRealOnlyForwardTransform(b.data(), true);

    for (int i = 0; i <= fftSize; i += 2) {
        const auto real = a[i] * b[i] + a[i + 1] * b[i + 1];
        const auto imaginary = a[i] * b[i + 1] - a[i + 1] * b[i];
        a[i] = real;
        a[i + 1] = imaginary;
    }
    fft.performRealOnlyInverseTransform(a.data());

    const auto aEnergy = energyPrefix(original);
    const auto bEnergy = energyPrefix(mastered);
    const int shorter = std::min(aCount, bCount);
    Match best;
    double bestRank = 0;
    for (int lag = minimum - aCount; lag <= bCount - minimum; ++lag) {
        const int count = commonCount(aCount, bCount, lag);
        const int aStart = std::max(0, -lag);
        const int bStart = std::max(0, lag);
        const double energy = (aEnergy[aStart + count] - aEnergy[aStart])
                            * (bEnergy[bStart + count] - bEnergy[bStart]);
        if (energy <= 1e-16)
            continue;

        const auto score = std::min(1.0, std::abs(a[lag < 0 ? fftSize + lag : lag]) / std::sqrt(energy));
        const auto rank = score * std::sqrt(static_cast<double>(count) / shorter);
        if (rank > bestRank) {
            best = {lag, score};
            bestRank = rank;
        }
    }
    return best;
}

double squaredSum(const float* samples, int count)
{
    float energy = 0;
    vDSP_svesq(samples, 1, &energy, static_cast<vDSP_Length>(count));
    return energy;
}

const float* alignmentChannel(const juce::AudioBuffer<float>& audio, int preferred)
{
    return audio.getReadPointer(std::min(preferred, audio.getNumChannels() - 1));
}

Match matchWindow(const float* original, const float* mastered, int start, int width,
                  int masteredCount, int approximateLag, int radius)
{
    const auto energy = squaredSum(original + start, width);
    if (energy < 1e-9 * width)
        return {};

    Match best;
    for (int lag = approximateLag - radius; lag <= approximateLag + radius; ++lag) {
        const int right = start + lag;
        if (right < 0 || right + width > masteredCount)
            continue;

        const auto otherEnergy = squaredSum(mastered + right, width);
        if (otherEnergy < 1e-9 * width)
            continue;

        float dot = 0;
        vDSP_dotpr(original + start, 1, mastered + right, 1, &dot, static_cast<vDSP_Length>(width));
        const auto score = std::min(1.0, std::abs(dot) / std::sqrt(energy * otherEnergy));
        if (score > best.score)
            best = {lag, score};
    }
    return best;
}

Alignment alignChannel(const juce::AudioBuffer<float>& original,
                       const juce::AudioBuffer<float>& mastered, int sampleRate)
{
    const int aCount = original.getNumSamples();
    const int bCount = mastered.getNumSamples();
    const int step = std::max(1, sampleRate / 2'000);
    const int channel = original.getNumChannels() == 2
        && squaredSum(original.getReadPointer(1), aCount) > 2 * squaredSum(original.getReadPointer(0), aCount)
        ? 1 : 0;
    const auto* a = alignmentChannel(original, channel);
    const auto* b = alignmentChannel(mastered, channel);
    const auto reducedOriginal = reduceWaveform(a, aCount, step);
    const auto reducedMastered = reduceWaveform(b, bCount, step);
    const int minimum = static_cast<int>((std::min(reducedOriginal.size(), reducedMastered.size()) + 1) / 2);
    const auto coarse = coarseMatch(reducedOriginal, reducedMastered, minimum);
    if (coarse.score < 0.28)
        return {};

    const int approximateLag = coarse.lag * step;
    const int count = commonCount(aCount, bCount, approximateLag);
    const int start = std::max(0, -approximateLag);
    const int width = std::min(sampleRate / 5, count / 6);
    const int radius = std::max(step * 3, sampleRate / 250);
    std::vector<Match> matches;

    // Check independent regions so an edit or drift doesn't appear as a single global delay.
    for (int region = 0; region < 3; ++region) {
        const int left = start + count * region / 3;
        const int right = start + count * (region + 1) / 3 - width;
        int strongest = left;
        double strongestEnergy = 0;
        for (int i = 0; i <= 12; ++i) {
            const int candidate = left + (right - left) * i / 12;
            const auto energy = squaredSum(a + candidate, width);
            if (energy > strongestEnergy) {
                strongest = candidate;
                strongestEnergy = energy;
            }
        }

        const auto match = matchWindow(a, b, strongest, width, bCount, approximateLag, radius);
        if (match.score >= 0.50)
            matches.push_back(match);
        else if (strongestEnergy > 1e-7 * width)
            return {};
    }

    if (matches.size() < 2)
        return {};

    const auto [first, last] = std::minmax_element(matches.begin(), matches.end(),
        [](const auto& lhs, const auto& rhs) { return lhs.lag < rhs.lag; });
    if (last->lag - first->lag > std::max(3, sampleRate / 1'000))
        return {};

    const auto best = *std::max_element(matches.begin(), matches.end(),
        [](const auto& lhs, const auto& rhs) { return lhs.score < rhs.score; });
    return {std::max(0, -best.lag), std::max(0, best.lag),
            commonCount(aCount, bCount, best.lag), best.score};
}

std::vector<float> reduceMono(const juce::AudioBuffer<float>& audio, int start, int blocks, int step)
{
    auto mono = reduceWaveform(audio.getReadPointer(0, start), blocks * step, step);
    if (audio.getNumChannels() == 2) {
        const auto right = reduceWaveform(audio.getReadPointer(1, start), blocks * step, step);
        for (int i = 0; i < blocks; ++i)
            mono[i] = (mono[i] + right[i]) * 0.5f;
    }
    return mono;
}

Alignment alignMonoWindows(const juce::AudioBuffer<float>& original,
                           const juce::AudioBuffer<float>& mastered, int sampleRate, int approximateLag)
{
    // Long mono excerpts keep a few altered transients or stereo changes from vetoing alignment.
    const int step = std::max(1, sampleRate / 8'000);
    const int available = commonCount(original.getNumSamples(), mastered.getNumSamples(), approximateLag);
    const int originalStart = std::max(0, -approximateLag);
    const int blocks = std::min(5 * sampleRate, available / 5) / step;
    const int width = blocks * step;
    std::vector<Match> matches;
    const int radius = sampleRate;

    for (int region = 1; region <= 3; ++region) {
        const int start = originalStart + available * region / 4 - width / 2;
        const int searchCenter = start + approximateLag;
        const int searchStart = std::max(0, searchCenter - radius);
        const int searchEnd = std::min(mastered.getNumSamples(), searchCenter + width + radius);
        const int searchBlocks = (searchEnd - searchStart) / step;
        const auto a = reduceMono(original, start, blocks, step);
        const auto b = reduceMono(mastered, searchStart, searchBlocks, step);
        const auto match = coarseMatch(a, b, blocks);
        if (match.score >= 0.75)
            matches.push_back({searchStart - start + match.lag * step, match.score});
    }

    if (matches.size() < 2)
        return {};

    std::sort(matches.begin(), matches.end(), [](const auto& a, const auto& b) { return a.lag < b.lag; });
    if (matches.back().lag - matches.front().lag > sampleRate / 500)
        return {};

    const int lag = (matches[(matches.size() - 1) / 2].lag + matches[matches.size() / 2].lag) / 2;
    const double score = std::min_element(matches.begin(), matches.end(),
        [](const auto& a, const auto& b) { return a.score < b.score; })->score;
    return {std::max(0, -lag), std::max(0, lag),
            commonCount(original.getNumSamples(), mastered.getNumSamples(), lag), score};
}

Alignment alignMono(const juce::AudioBuffer<float>& original,
                    const juce::AudioBuffer<float>& mastered, int sampleRate)
{
    // Estimate delay across the files before using bounded searches around each excerpt.
    const int step = std::max(1, sampleRate / 2'000);
    const int aBlocks = original.getNumSamples() / step;
    const int bBlocks = mastered.getNumSamples() / step;
    const int minimum = (std::min(aBlocks, bBlocks) + 1) / 2;
    const auto coarse = coarseMatch(reduceMono(original, 0, aBlocks, step),
                                    reduceMono(mastered, 0, bBlocks, step), minimum);

    if (coarse.score >= 0.28 && coarse.lag != 0) {
        const auto aligned = alignMonoWindows(original, mastered, sampleRate, coarse.lag * step);
        if (aligned.count > 0)
            return aligned;
    }

    return alignMonoWindows(original, mastered, sampleRate, 0);
}
}

Alignment alignAudio(const juce::AudioBuffer<float>& original,
                     const juce::AudioBuffer<float>& mastered, int sampleRate)
{
    if (std::min(original.getNumSamples(), mastered.getNumSamples()) < sampleRate / 2)
        return {};

    const auto alignment = alignChannel(original, mastered, sampleRate);
    return alignment.count > 0 ? alignment : alignMono(original, mastered, sampleRate);
}
