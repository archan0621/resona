#include "FactoryMastering.hpp"
#include "MasteringInternal.hpp"
#include "WavReaderInternal.hpp"

#include <Accelerate/Accelerate.h>
#include <numeric>

namespace {
constexpr double peakGuard = 0.05;

enum FactoryPreset { balance, preserve, quietLift, snap, weight, open, warm, wide, center, dense, switchTest, presetCount };

struct SpectralStats {
    double bassShare{};
    double subShare{};
    double bodyContrast{};
    double presenceContrast{};
    double highShare{};
    double wideBass{};
    double mudFrequency{};
    double mudVariation{};
    double edgeFrequency{};
    double edgeVariation{};
};

struct SourceStats {
    ResonaLoudness meter;
    SpectralStats tone;
    double quiet{};
    double median{};
    double loud{};
    double quietContrast{};
    double transientCrest{};
    double sideToMid{};
};

struct FactoryPlan {
    ResonaMasteringSettings dsp{};
    double presenceGain{};
    double presenceFrequency{};
    double dynamicLow{};
    double dynamicHigh{};
    double bassSide{1};
    double upperSide{1};
    double bodySideGain{};
    double airSideGain{};
    double target{};
    double limiterHeadroom{};
    double maxLift{};
    double attackAccent{};
    double sustainCut{};
    double saturationMix{};
    double saturationFrequency{};
};

double db(double power) { return 10 * std::log10(std::max(1e-16, power)); }
float amplitude(double value) { return static_cast<float>(std::pow(10.0, value / 20.0)); }

double quantile(std::vector<double>& values, double percentile)
{
    if (values.empty())
        return 0;
    const auto middle = values.begin() + static_cast<std::ptrdiff_t>((values.size() - 1) * percentile);
    std::nth_element(values.begin(), middle, values.end());
    return *middle;
}

SpectralStats scanSpectrum(const juce::AudioBuffer<float>& audio, int rate)
{
    constexpr int order = 13;
    constexpr int fftSize = 1 << order;
    constexpr std::array<double, 13> edges{20, 45, 95, 160, 230, 330, 500, 950, 1800, 3100, 4800, 7600, 18000};
    constexpr size_t count = edges.size() - 1;
    constexpr std::array<double, count> centers{32, 67, 123, 192, 275, 410, 690, 1310, 2360, 3860, 6050, 11700};
    const auto usable = std::min(fftSize, audio.getNumSamples());
    const auto step = std::max(fftSize / 2, (audio.getNumSamples() + 899) / 900);
    const juce::dsp::FFT fft(order);
    const juce::dsp::WindowingFunction<float> window(usable, juce::dsp::WindowingFunction<float>::hann, false);
    std::vector<float> left(2 * fftSize), right(2 * fftSize);
    std::array<double, count> summed{};
    std::array<std::vector<double>, count> relative;
    std::array<size_t, fftSize / 2> binBand{};
    for (size_t k = 1; k < binBand.size(); ++k) {
        const auto hz = static_cast<double>(k) * rate / fftSize;
        const auto band = std::upper_bound(edges.begin(), edges.end(), hz);
        binBand[k] = band == edges.begin() || band == edges.end() ? count : static_cast<size_t>(band - edges.begin() - 1);
    }

    const bool stereo = audio.getNumChannels() == 2;
    const auto prepare = [&](std::vector<float>& samples, int channel, int offset) {
        std::fill(samples.begin(), samples.end(), 0);
        std::copy_n(audio.getReadPointer(channel, offset), usable, samples.begin());
        window.multiplyWithWindowingTable(samples.data(), usable);
        fft.performRealOnlyForwardTransform(samples.data(), true);
    };
    double bassSide = 0, bassMid = 0;
    for (int offset = 0; offset + usable <= audio.getNumSamples(); offset += step) {
        prepare(left, 0, offset);
        if (stereo)
            prepare(right, 1, offset);
        std::array<double, count> power{};
        double localSide = 0, localMid = 0;
        for (size_t k = 1; k < binBand.size(); ++k) {
            const auto band = binBand[k];
            if (band == count)
                continue;
            const double lReal = left[2 * k], lImag = left[2 * k + 1];
            const double rReal = stereo ? right[2 * k] : lReal;
            const double rImag = stereo ? right[2 * k + 1] : lImag;
            power[band] += (lReal*lReal + lImag*lImag + rReal*rReal + rImag*rImag) * 0.5;
            if (stereo && band <= 2) {
                localMid += (lReal+rReal)*(lReal+rReal) + (lImag+rImag)*(lImag+rImag);
                localSide += (lReal-rReal)*(lReal-rReal) + (lImag-rImag)*(lImag-rImag);
            }
        }
        const auto total = std::accumulate(power.begin(), power.end(), 0.0);
        if (total < usable * usable * 1e-7)
            continue;
        bassMid += localMid;
        bassSide += localSide;
        for (size_t i = 0; i < count; ++i) {
            summed[i] += power[i];
            if (centers[i] < rate * 0.46)
                relative[i].push_back(db(power[i] / total));
        }
    }

    SpectralStats stats;
    const auto whole = std::accumulate(summed.begin(), summed.end(), 0.0);
    if (whole <= 0)
        return stats;
    stats.subShare = summed[0] / whole;
    stats.bassShare = (summed[1] + summed[2]) / whole;
    stats.highShare = (summed[9] + summed[10] + summed[11]) / whole;
    stats.bodyContrast = db(summed[3] + summed[4] + summed[5]) - db(summed[2] + summed[6]);
    stats.presenceContrast = db(summed[8] + summed[9]) - db(summed[6] + summed[7]);
    stats.wideBass = db(bassSide) - db(bassMid);
    for (const size_t i : {3, 4, 5, 9, 10}) {
        if (relative[i].size() < 6 || summed[i] / whole < 0.003)
            continue;
        const auto median = quantile(relative[i], 0.50);
        const auto upper = quantile(relative[i], 0.88);
        const double variation = upper - median;
        auto& largest = i < 6 ? stats.mudVariation : stats.edgeVariation;
        auto& frequency = i < 6 ? stats.mudFrequency : stats.edgeFrequency;
        if (variation > largest) {
            largest = variation;
            frequency = centers[i];
        }
    }
    return stats;
}

SourceStats inspectSource(const juce::AudioBuffer<float>& audio, int rate)
{
    SourceStats source;
    source.meter = measureMasteringLoudness(audio, rate);
    source.tone = scanSpectrum(audio, rate);
    const auto windows = measureLevelWindows(audio, rate, 0, audio.getNumSamples());
    std::vector<double> levels, crests, widths;
    const auto loudest = std::max_element(windows.begin(), windows.end(),
        [](const auto& a, const auto& b) { return a.inputDb < b.inputDb; })->inputDb;
    const auto floor = std::max(-72.0, loudest - 44);
    for (const auto& window : windows) {
        if (window.shortDb < floor || window.inputDb < floor)
            continue;
        levels.push_back(window.inputDb);
        crests.push_back(window.peakDb - window.shortDb);
        if (std::isfinite(window.stereoWidthDb))
            widths.push_back(window.stereoWidthDb);
    }

    source.quiet = quantile(levels, 0.12);
    source.median = quantile(levels, 0.50);
    source.loud = quantile(levels, 0.86);
    const auto middleQuiet = quantile(levels, 0.25);
    source.quietContrast = source.loud - middleQuiet;
    source.transientCrest = quantile(crests, 0.77);
    source.sideToMid = widths.empty() ? -160 : quantile(widths, 0.50);
    return source;
}

FactoryPlan makePlan(FactoryPreset preset, const SourceStats& s, int rate, ResonaFactorySettings settings)
{
    const auto& tone = s.tone;
    FactoryPlan plan;
    plan.dsp = {
        .lowFrequency = 85, .midFrequency = std::clamp(tone.mudFrequency, 180.0, 360.0),
        .midQ = 0.85, .highFrequency = std::min(5600.0, rate * 0.39),
        .threshold = std::clamp(s.loud + 3, -35.0, -5.0), .ratio = 1, .attackMs = 25, .releaseMs = 145,
        .ceiling = settings.ceiling - peakGuard, .stereoWidth = 100
    };
    auto& dsp = plan.dsp;
    plan.presenceFrequency = std::min(2450.0, rate * 0.34);
    const auto bodyCorrection = std::clamp((tone.bodyContrast - 1.4) * 0.35, 0.0, 1.8);
    const auto lowVariation = std::clamp((tone.mudVariation - 4.0) * 0.35, 0.0, 1.8);
    const auto edgeVariation = std::clamp((tone.edgeVariation - 4.0) * 0.27, 0.0, 1.3);
    const auto detailRoom = std::clamp((s.loud - s.quiet - 4.0) * 1.45, 0.0, 10.5);
    plan.target = -12.8;
    plan.limiterHeadroom = 1.0;
    switch (preset) {
    case balance:
        dsp.midGain = -1.1 - bodyCorrection;
        dsp.highGain = std::clamp((0.09 - tone.highShare) * 26, -1.8, 1.8);
        dsp.lowGain = -std::clamp((tone.subShare - 0.18) * 8, 0.0, 2.0);
        dsp.threshold = std::clamp(s.loud - 0.5, -42.0, -5.0);
        dsp.ratio = 1.55;
        plan.presenceFrequency = 1150;
        plan.presenceGain = 1.9;
        plan.dynamicLow = lowVariation * 0.75;
        plan.dynamicHigh = edgeVariation * 0.75;
        plan.bassSide = 0.82;
        break;
    case preserve:
        plan.target = -14.0;
        plan.limiterHeadroom = 0;
        dsp.lowFrequency = 40;
        dsp.lowGain = -0.9;
        dsp.highFrequency = std::min(7900.0, rate * 0.39);
        dsp.highGain = 1.3;
        plan.attackAccent = 1.9;
        break;
    case quietLift:
        plan.target = -11.2;
        plan.limiterHeadroom = 1.2;
        dsp.midGain = -0.8 - bodyCorrection * 0.65;
        dsp.highFrequency = std::min(7600.0, rate * 0.39);
        dsp.highGain = 2.5;
        dsp.attackMs = 13;
        dsp.releaseMs = 150;
        plan.maxLift = std::min(12.0, detailRoom * 1.3);
        plan.bodySideGain = 1.5;
        break;
    case snap:
        plan.target = -12.5;
        plan.limiterHeadroom = 0.25;
        plan.attackAccent = std::clamp(5.4 - (s.transientCrest - 9) * 0.23, 3.2, 6.0);
        plan.sustainCut = 2.4;
        dsp.lowFrequency = 110;
        dsp.lowGain = tone.bassShare < 0.4 ? 1.5 : 0.4;
        dsp.midGain = -1.6;
        plan.presenceFrequency = 2900;
        plan.presenceGain = 3.1;
        plan.dynamicLow = lowVariation;
        plan.bassSide = 0.74;
        break;
    case weight:
        dsp.lowFrequency = 70;
        dsp.lowGain = std::clamp((0.55 - tone.bassShare) * 9, 0.0, 2.8);
        if (tone.subShare > 0.19)
            dsp.lowGain = 0;
        dsp.midFrequency = 115;
        dsp.midQ = 0.78;
        dsp.midGain = std::clamp(5.3 - (tone.bassShare - 0.25) * 7, 2.2, 6.0);
        dsp.highGain = -1.1;
        plan.dynamicLow = lowVariation;
        plan.bassSide = 0.60;
        plan.saturationMix = 0.32;
        plan.saturationFrequency = 155;
        break;
    case open: {
        // A dark mix can take a broad shelf. Back off as the input already contains more high-band energy.
        const auto airRoom = std::clamp((0.14 - tone.highShare) / 0.12, 0.0, 1.0);
        plan.target = -9.2;
        plan.limiterHeadroom = 2.8;
        dsp.lowFrequency = 54;
        dsp.lowGain = std::clamp(1.8 + (0.43 - tone.bassShare) * 14, 0.0, 3.0)
                    * std::clamp(1 - tone.subShare * 4, 0.0, 1.0);
        dsp.midGain = -std::clamp(2.3 + bodyCorrection * 0.9, 2.3, 3.8);
        dsp.midQ = 0.65;
        dsp.highFrequency = std::min(3900.0, rate * 0.39);
        dsp.highGain = 0.6 + airRoom * 8.6;
        plan.presenceGain = std::clamp((1.0 - tone.presenceContrast) * 0.30, 0.3, 1.7);
        plan.dynamicHigh = edgeVariation;
        plan.bassSide = tone.wideBass < -15 ? 1.75 : 1.03;
        plan.bodySideGain = s.sideToMid < -7 ? 2.4 : 0.85;
        plan.airSideGain = 0.6;
        dsp.threshold = std::clamp(s.loud - 1.0, -42.0, -5.0);
        dsp.ratio = 1.75;
        dsp.attackMs = 17;
        dsp.releaseMs = 105;
        plan.maxLift = std::min(10.5, detailRoom * 1.15);
        break;
    }
    case warm:
        dsp.highFrequency = std::min(2750.0, rate * 0.39);
        dsp.highGain = -std::clamp(3.4 + tone.highShare * 10, 3.4, 5.4);
        dsp.midFrequency = 330;
        dsp.midQ = 0.60;
        dsp.midGain = std::clamp(3.0 - bodyCorrection, 1.2, 3.0);
        plan.dynamicHigh = edgeVariation * 0.8;
        plan.saturationMix = 0.44;
        plan.saturationFrequency = 670;
        plan.airSideGain = -1.8;
        break;
    case wide:
        plan.upperSide = 1 + 0.65 * std::clamp((-3 - s.sideToMid) / 9, 0.0, 1.0);
        if (s.sideToMid < -32)
            plan.upperSide = 1.18;
        plan.bassSide = 0.74;
        plan.airSideGain = s.sideToMid < -5 ? 2.3 : 0.7;
        dsp.midGain = -1.0;
        dsp.highGain = 1.0;
        break;
    case center:
        plan.upperSide = s.sideToMid < -23 ? 0.80 : 0.54;
        plan.bassSide = tone.wideBass < -20 ? 0.92 : 0.55;
        plan.bodySideGain = -1.8;
        plan.presenceFrequency = 1900;
        plan.presenceGain = 2.4;
        dsp.lowFrequency = 125;
        dsp.lowGain = -1.7;
        break;
    case dense:
        plan.target = -9.5;
        plan.limiterHeadroom = 2.8;
        dsp.threshold = std::clamp(s.loud - 3.0, -42.0, -5.0);
        dsp.ratio = s.transientCrest > 12 ? 3.4 : 2.8;
        dsp.attackMs = 10;
        dsp.releaseMs = 150;
        dsp.lowGain = -1.1;
        dsp.midFrequency = 650;
        dsp.midGain = 1.75;
        dsp.highGain = -1.2;
        plan.dynamicLow = lowVariation * 0.75;
        plan.dynamicHigh = edgeVariation * 0.5;
        plan.maxLift = std::clamp((s.loud - s.quiet - 5) * 0.30, 0.0, 4.5);
        plan.bassSide = 0.74;
        break;
    case switchTest:
        plan.target = -14;
        break;
    case presetCount:
        break;
    }
    dsp.midFrequency = std::min(dsp.midFrequency, rate * 0.39);
    plan.presenceFrequency = std::min(plan.presenceFrequency, rate * 0.39);
    if (settings.overrideTarget)
        plan.target = settings.targetLUFS;

    // Scale colour and dynamics independently of the final loudness target.
    // Width is a gain ratio, so scale its distance from unity in dB.
    const auto intensity = settings.intensity;
    dsp.lowGain = std::clamp(dsp.lowGain * intensity, -12.0, 12.0);
    dsp.midGain = std::clamp(dsp.midGain * intensity, -12.0, 12.0);
    dsp.highGain = std::clamp(dsp.highGain * intensity, -12.0, 12.0);
    plan.presenceGain *= intensity;
    plan.dynamicLow *= intensity;
    plan.dynamicHigh *= intensity;
    plan.attackAccent *= intensity;
    plan.sustainCut *= intensity;
    plan.saturationMix *= intensity;
    plan.bodySideGain *= intensity;
    plan.airSideGain *= intensity;
    plan.upperSide = std::pow(plan.upperSide, intensity);
    plan.bassSide = std::pow(plan.bassSide, intensity);
    plan.maxLift = std::min(15.0, plan.maxLift * intensity);

    // Leave already loud, low-crest material more room to breathe. A loudness
    // override never grants unbounded limiter drive to reach its target.
    const auto denseLevel = std::clamp((s.meter.integrated + 14) / 5, 0.0, 1.0);
    const auto lowCrest = std::clamp((10 - s.transientCrest) / 5, 0.0, 1.0);
    const auto dynamics = intensity * (1 - 0.45 * denseLevel * lowCrest);
    dsp.ratio = 1 + (dsp.ratio - 1) * dynamics;
    plan.limiterHeadroom = std::min(3.0, plan.limiterHeadroom * dynamics);

    if (plan.maxLift > 0.1 && (preset == open || preset == quietLift)) {
        // Lift details across several quiet level bands, with the strongest lift below
        // the main body of the mix. Roll back below the musical floor to protect fades.
        const double anchor = std::clamp(s.loud, -50.0, 6.0);
        const double lift = plan.maxLift;
        dsp.gainCurve = {{anchor - 42, 0}, {anchor - 34, lift * 0.50}, {anchor - 27, lift},
                         {anchor - 20, lift * 0.66}, {anchor - 12, lift * 0.34},
                         {anchor - 4, 0}, {anchor, 0}};
    } else if (plan.maxLift > 0.1) {
        // Let the gain fall back toward unity below the musical floor, including fades and silence.
        const auto quiet = std::clamp(s.quiet, -70.0, -6.0);
        const auto middle = std::clamp(s.median, quiet + 1.0, 3.0);
        const auto loud = std::clamp(s.loud, middle + 1.0, 10.0);
        dsp.gainCurve = {{quiet - 16, 0}, {quiet - 6, plan.maxLift * 0.40}, {quiet, plan.maxLift},
                         {middle, plan.maxLift * 0.32}, {loud, 0}};
    }
    return plan;
}

FactoryPreset recommend(const SourceStats& s)
{
    if (s.quietContrast > 7.5 && s.loud - s.quiet >= 9)
        return quietLift;
    if (s.meter.integrated > -11 && s.transientCrest < 9.5)
        return preserve;
    if (s.tone.bodyContrast > 2.8 && s.tone.highShare < 0.08)
        return open;
    if (s.tone.highShare > 0.18 && s.tone.edgeVariation > 5.0)
        return warm;
    return balance;
}

void addPresence(juce::AudioBuffer<float>& audio, int rate, const FactoryPlan& plan)
{
    if (plan.presenceGain == 0)
        return;
    const auto shape = MasteringEQ::makePeakFilter(rate, static_cast<float>(plan.presenceFrequency), 0.75f,
                                                    amplitude(plan.presenceGain));
    for (int channel = 0; channel < audio.getNumChannels(); ++channel) {
        juce::dsp::IIR::Filter<float> filter(shape);
        auto* samples = audio.getWritePointer(channel);
        for (int i = 0; i < audio.getNumSamples(); ++i)
            samples[i] = filter.processSample(samples[i]);
    }
}

double bandThreshold(const juce::AudioBuffer<float>& source, int rate, MasteringEQ::Ptr shape)
{
    const int step = std::max(1, juce::roundToInt(rate * 0.020));
    const int stride = std::max(step, (source.getNumSamples() + 999) / 1000);
    const int channels = source.getNumChannels();
    std::array<juce::dsp::IIR::Filter<float>, 2> filters{juce::dsp::IIR::Filter<float>(shape), juce::dsp::IIR::Filter<float>(shape)};
    std::vector<double> energies;
    for (int start = 0; start + step <= source.getNumSamples(); start += stride) {
        double energy = 0;
        for (int ch = 0; ch < channels; ++ch) {
            auto& filter = filters[ch];
            filter.reset();
            const auto* samples = source.getReadPointer(ch, std::max(0, start - step));
            const auto warmup = std::min(step, start);
            for (int i = 0; i < warmup; ++i)
                filter.processSample(samples[i]);
            for (int i = 0; i < step; ++i) {
                const auto filtered = filter.processSample(samples[warmup + i]);
                energy += static_cast<double>(filtered) * filtered;
            }
        }
        const auto level = db(energy / (step * channels));
        if (level > -75)
            energies.push_back(level);
    }
    return energies.size() >= 5 ? quantile(energies, 0.80) + 1.2 : 100;
}

double tameBand(juce::AudioBuffer<float>& audio, const juce::AudioBuffer<float>& source,
                int rate, double frequency, double amount)
{
    if (frequency <= 0 || frequency >= rate * 0.46 || amount <= 0)
        return 0;
    const bool low = frequency < 600;
    const auto shape = MasteringEQ::makeBandPass(rate, static_cast<float>(frequency), low ? 1.6f : 2.4f);
    const auto threshold = bandThreshold(source, rate, shape);
    if (threshold >= 100)
        return 0;
    std::array<juce::dsp::IIR::Filter<float>, 2> filters{juce::dsp::IIR::Filter<float>(shape), juce::dsp::IIR::Filter<float>(shape)};
    auto* left = audio.getWritePointer(0);
    const bool stereo = audio.getNumChannels() == 2;
    auto* right = stereo ? audio.getWritePointer(1) : nullptr;
    const double attack = std::exp(-1 / (rate * (low ? 0.024 : 0.010)));
    const double release = std::exp(-1 / (rate * (low ? 0.125 : 0.078)));
    const double thresholdPower = std::pow(10, threshold / 10);
    const int updateEvery = std::max(1, rate / 1000);
    double envelope = 0, largest = 0;
    float adjustment = 0, delta = 0;
    for (int i = 0; i < audio.getNumSamples(); ++i) {
        const float l = filters[0].processSample(left[i]);
        const float r = stereo ? filters[1].processSample(right[i]) : l;
        const double power = (static_cast<double>(l)*l + static_cast<double>(r)*r) * 0.5;
        const auto time = power > envelope ? attack : release;
        envelope = power + time * (envelope - power);
        if (i % updateEvery == 0) {
            const double cut = envelope > thresholdPower ? std::min(amount, db(envelope / thresholdPower) * 0.45) : 0;
            largest = std::max(largest, cut);
            delta = (amplitude(-cut) - 1 - adjustment) / updateEvery;
        }
        adjustment += delta;
        left[i] += l * adjustment;
        if (stereo)
            right[i] += r * adjustment;
    }
    return largest;
}

void shapeAttacks(juce::AudioBuffer<float>& audio, int rate, double loudLevel, const FactoryPlan& plan)
{
    if (plan.attackAccent <= 0)
        return;

    const auto coefficient = [rate](double seconds) { return std::exp(-1 / (rate * seconds)); };
    const double fastAttack = coefficient(0.0008), fastRelease = coefficient(0.007);
    const double bodyAttack = coefficient(0.028), bodyRelease = coefficient(0.105);
    const double trigger = amplitude(std::clamp(loudLevel - 19, -63.0, -14.0));
    const int interval = std::max(1, rate / 1000);
    auto* left = audio.getWritePointer(0);
    auto* right = audio.getNumChannels() == 2 ? audio.getWritePointer(1) : nullptr;
    double edge = 0, body = 0;
    float gain = 1, step = 0;
    for (int frame = 0; frame < audio.getNumSamples(); ++frame) {
        const double peak = std::max(std::abs(left[frame]), right ? std::abs(right[frame]) : 0.0f);
        const double fast = peak > edge ? fastAttack : fastRelease;
        const double slow = peak > body ? bodyAttack : bodyRelease;
        edge = peak + fast * (edge - peak);
        body = peak + slow * (body - peak);
        if (frame % interval == 0) {
            const double onset = 20 * std::log10((edge + trigger) / (body + trigger));
            const double active = std::clamp(edge / trigger - 0.75, 0.0, 1.0);
            const double accent = plan.attackAccent * std::clamp((onset - 0.55) / 4.3, 0.0, 1.0);
            const double sustain = plan.sustainCut * std::clamp((1.1 - onset) / 1.1, 0.0, 1.0);
            step = (amplitude(active * (accent - sustain)) - gain) / interval;
        }
        gain += step;
        left[frame] *= gain;
        if (right)
            right[frame] *= gain;
    }
}

void colorBody(juce::AudioBuffer<float>& audio, int rate, double loudLevel, const FactoryPlan& plan)
{
    if (plan.saturationMix <= 0)
        return;

    const float knee = amplitude(std::clamp(loudLevel - 7, -38.0, -9.0));
    const auto coefficients = MasteringEQ::makeLowPass(rate,
        static_cast<float>(std::min(plan.saturationFrequency, rate * 0.10)));
    for (int channel = 0; channel < audio.getNumChannels(); ++channel) {
        juce::dsp::IIR::Filter<float> body(coefficients);
        auto* samples = audio.getWritePointer(channel);
        for (int frame = 0; frame < audio.getNumSamples(); ++frame) {
            const float clean = body.processSample(samples[frame]);
            const float drive = clean / knee;
            const float saturated = clean / std::sqrt(1.0f + drive * drive);
            samples[frame] += static_cast<float>(plan.saturationMix) * (saturated - clean);
        }
    }
}

// Keep the low shelf accurate even at 192 kHz. Rendering and display share these coefficients.
using TrimEQ = juce::dsp::IIR::Coefficients<double>;

std::array<TrimEQ::Ptr, 3> trimFilters(const ResonaFactorySettings& settings, int rate)
{
    std::array<TrimEQ::Ptr, 3> filters{};
    const auto gain = [](double value) { return std::pow(10.0, value / 20.0); };
    if (settings.bassDB != 0)
        filters[0] = TrimEQ::makeLowShelf(rate, settings.bassHz, 0.7071, gain(settings.bassDB));
    if (settings.midDB != 0)
        filters[1] = TrimEQ::makePeakFilter(rate, settings.midHz, 0.8, gain(settings.midDB));
    if (settings.trebleDB != 0)
        filters[2] = TrimEQ::makeHighShelf(rate, std::min(settings.trebleHz, rate * 0.39),
                                           0.7071, gain(settings.trebleDB));
    return filters;
}

void applyTrims(juce::AudioBuffer<float>& audio, int rate, const ResonaFactorySettings& settings)
{
    for (const auto& shape : trimFilters(settings, rate)) {
        if (!shape)
            continue;
        for (int channel = 0; channel < audio.getNumChannels(); ++channel) {
            juce::dsp::IIR::Filter<double> filter(shape);
            auto* samples = audio.getWritePointer(channel);
            for (int i = 0; i < audio.getNumSamples(); ++i)
                samples[i] = static_cast<float>(filter.processSample(samples[i]));
        }
    }
}

void shapeStereo(juce::AudioBuffer<float>& audio, int rate, const FactoryPlan& plan, double width)
{
    if (audio.getNumChannels() != 2)
        return;
    const auto bass = plan.bassSide != plan.upperSide
        ? MasteringEQ::makeLowShelf(rate, 95.0f, 0.7071f, static_cast<float>(plan.bassSide / plan.upperSide)) : nullptr;
    const auto body = plan.bodySideGain != 0
        ? MasteringEQ::makePeakFilter(rate, static_cast<float>(std::min(445.0, rate * 0.39)),
                                      0.74f, amplitude(plan.bodySideGain)) : nullptr;
    const auto air = plan.airSideGain != 0
        ? MasteringEQ::makeHighShelf(rate, static_cast<float>(std::min(2700.0, rate * 0.39)),
                                     0.7071f, amplitude(plan.airSideGain)) : nullptr;
    // Scale the side separately so a mono setting leaves the preset shelf ratio well-defined.
    const auto sideScale = plan.upperSide * width;
    if (sideScale == 1 && !bass && !body && !air)
        return;
    juce::dsp::IIR::Filter<float> bassFilter, bodyFilter, airFilter;
    if (bass) bassFilter.coefficients = bass;
    if (body) bodyFilter.coefficients = body;
    if (air) airFilter.coefficients = air;
    auto* left = audio.getWritePointer(0);
    auto* right = audio.getWritePointer(1);
    for (int i = 0; i < audio.getNumSamples(); ++i) {
        const float mid = (left[i] + right[i]) * 0.5f;
        // Change only the Side signal so the center signal survives mono summing.
        float side = (left[i] - right[i]) * static_cast<float>(0.5 * sideScale);
        if (bass) side = bassFilter.processSample(side);
        if (body) side = bodyFilter.processSample(side);
        if (air) side = airFilter.processSample(side);
        left[i] = mid + side;
        right[i] = mid - side;
    }
}

void applySwitchTest(juce::AudioBuffer<float>& audio, int rate, double sourceLoudness)
{
    const auto highPass = MasteringEQ::makeHighPass(rate, 430.0f);
    const auto lowPass = MasteringEQ::makeLowPass(rate, 1680.0f);
    const int period = rate / 2;
    const float boost = amplitude(std::clamp(-18 - sourceLoudness, 0.0, 48.0));

    for (int channel = 0; channel < audio.getNumChannels(); ++channel) {
        juce::dsp::IIR::Filter<float> lowCut(highPass), highCut(lowPass);
        auto* samples = audio.getWritePointer(channel);
        for (int frame = 0; frame < audio.getNumSamples(); ++frame) {
            const float dry = samples[frame];
            const float telephone = highCut.processSample(lowCut.processSample(dry));
            const float phase = static_cast<float>(frame % period) / period;
            const float pulse = std::clamp(std::min(phase, 0.55f - phase) / 0.04f, 0.0f, 1.0f);
            // Keep a faint dry signal so a mix outside the telephone band can still be auditioned.
            samples[frame] = (0.92f * telephone + 0.08f * dry) * (0.12f + 0.88f * pulse) * boost;
        }
    }
}
}

struct ResonaFactorySession {
    juce::AudioBuffer<float> source;
    int rate{};
    SourceStats stats{};
};

ResonaFactorySession* resonaOpenFactorySession(const char* path, ResonaFactoryInfo& info)
{
    info = {};
    const auto wav = path && *path ? openWav(path) : nullptr;
    if (!wav || wav->numChannels > 2 || wav->sampleRate < 8000 || wav->sampleRate > 192000) {
        info.error = "Choose a mono or stereo WAV from 8 to 192 kHz.";
        return nullptr;
    }
    if (wav->lengthInSamples > 24'000'000) {
        info.error = "This WAV exceeds the 24 million sample-frame mastering limit.";
        return nullptr;
    }
    if (wav->lengthInSamples < wav->sampleRate / 2) {
        info.error = "Choose a WAV at least half a second long.";
        return nullptr;
    }
    auto session = std::make_unique<ResonaFactorySession>();
    session->rate = juce::roundToInt(wav->sampleRate);
    if (!readWavSamples(*wav, session->source)) {
        info.error = "Couldn’t read the WAV samples.";
        return nullptr;
    }
    session->stats = inspectSource(session->source, session->rate);
    info.source = session->stats.meter;
    if (!std::isfinite(info.source.integrated) || !std::isfinite(info.source.truePeak)) {
        info.error = "This WAV doesn’t have enough audible signal to master.";
        return nullptr;
    }
    info.recommended = recommend(session->stats);
    info.quietContrast = session->stats.quietContrast;
    info.highShare = session->stats.tone.highShare;
    return session.release();
}

void resonaCloseFactorySession(ResonaFactorySession* session)
{
    delete session;
}

ResonaFactoryRender resonaRenderFactory(const ResonaFactorySession* session, int profile, const char* outputPath)
{
    return resonaRenderFactoryConfigured(session, profile, outputPath, {});
}

std::string resonaValidateFactorySettings(ResonaFactorySettings settings)
{
    if (!(settings.intensity >= 0.5 && settings.intensity <= 1.5))
        return "Choose an intensity between 50% and 150%.";
    if (!(settings.ceiling >= -3 && settings.ceiling <= -1))
        return "Choose a peak ceiling between −3 and −1 dBTP.";
    if (!std::isfinite(settings.targetLUFS)
        || (settings.overrideTarget && !(settings.targetLUFS >= -18 && settings.targetLUFS <= -8)))
        return "Choose a loudness target between −18 and −8 LUFS.";
    for (const auto trim : {settings.bassDB, settings.midDB, settings.trebleDB})
        if (!(trim >= -6 && trim <= 6))
            return "Choose EQ gains between −6 and +6 dB.";
    if (!(settings.width >= 0 && settings.width <= 2))
        return "Choose a stereo width between 0% and 200%.";
    if (!(settings.bassHz >= 40 && settings.bassHz <= 300))
        return "Choose a bass frequency between 40 and 300 Hz.";
    if (!(settings.midHz >= 350 && settings.midHz <= 3000))
        return "Choose a mid frequency between 350 and 3000 Hz.";
    if (!(settings.trebleHz >= 3200 && settings.trebleHz <= 16000))
        return "Choose a treble frequency between 3200 and 16000 Hz.";
    return {};
}

std::vector<double> resonaFactoryEQCurve(ResonaFactorySettings settings, int rate, int count)
{
    if (rate < 8000 || rate > 192000 || count < 2 || count > 1024
        || !resonaValidateFactorySettings(settings).empty())
        return {};
    const auto filters = trimFilters(settings, rate);
    const auto upper = std::min(20000.0, rate * 0.49);
    std::vector<double> curve;
    curve.reserve(static_cast<size_t>(count));
    for (int i = 0; i < count; ++i) {
        const auto frequency = 20.0 * std::pow(upper / 20.0, static_cast<double>(i) / (count - 1));
        double magnitude = 1;
        for (const auto& filter : filters)
            if (filter)
                magnitude *= filter->getMagnitudeForFrequency(frequency, rate);
        curve.push_back(20 * std::log10(magnitude));
    }
    return curve;
}

ResonaFactoryRender resonaRenderFactoryConfigured(const ResonaFactorySession* session, int profile,
                                                  const char* outputPath, ResonaFactorySettings settings)
{
    ResonaFactoryRender result;
    if (!session || profile < 0 || profile >= presetCount) {
        result.error = "Choose an available preset.";
        return result;
    }
    if (!outputPath || !*outputPath) {
        result.error = "Choose a destination for the master.";
        return result;
    }
    result.error = resonaValidateFactorySettings(settings);
    if (!result.error.empty())
        return result;
    const juce::ScopedNoDenormals noDenormals;
    const auto rate = session->rate;
    const auto& stats = session->stats;
    const auto plan = makePlan(static_cast<FactoryPreset>(profile), stats, rate, settings);
    const auto margin = plan.dsp.ceiling;
    result.targetLUFS = plan.target;
    juce::AudioBuffer<float> render;
    render.makeCopyOf(session->source);

    if (profile == switchTest) {
        applySwitchTest(render, rate, stats.meter.integrated);
    } else {
        result.dynamicLowCut = tameBand(render, session->source, rate, stats.tone.mudFrequency, plan.dynamicLow);
        result.dynamicHighCut = tameBand(render, session->source, rate, stats.tone.edgeFrequency, plan.dynamicHigh);
        applyMasteringBody(render, rate, plan.dsp);
        addPresence(render, rate, plan);
        colorBody(render, rate, stats.loud, plan);
        shapeAttacks(render, rate, stats.loud, plan);
    }
    shapeStereo(render, rate, plan, settings.width);
    applyTrims(render, rate, settings);

    const auto prepared = measureMasteringLoudness(render, rate);
    if (!std::isfinite(prepared.integrated) || !std::isfinite(prepared.truePeak)) {
        result.error = "Couldn’t measure the processed audio.";
        return result;
    }
    const auto headroom = margin - prepared.truePeak;
    const auto gain = std::min({24.0, plan.target - prepared.integrated, headroom + plan.limiterHeadroom});
    if (plan.limiterHeadroom > 0 && gain > headroom)
        result.limiterReduction = applyMasteringOutput(render, rate, gain, margin);
    else
        render.applyGain(amplitude(gain));

    result.output = measureMasteringLoudness(render, rate);
    if (!std::isfinite(result.output.truePeak) || !std::isfinite(result.output.integrated)) {
        result.error = "Couldn’t verify the master’s true peak.";
        return result;
    }
    // A sample limiter may miss intersample peaks. Correct the measured result
    // with broadband trim, without putting the audio through a second limiter.
    const auto correction = std::min({0.0, margin - result.output.truePeak,
                                      plan.target - result.output.integrated});
    if (correction < -0.001) {
        render.applyGain(amplitude(correction));
        result.output = measureMasteringLoudness(render, rate);
    }
    if (!std::isfinite(result.output.truePeak) || !std::isfinite(result.output.integrated)
        || result.output.truePeak > settings.ceiling) {
        result.error = "The master failed the final true-peak check.";
        return result;
    }
    result.quietLift = plan.maxLift;
    result.highSideScale = render.getNumChannels() == 2 ? plan.upperSide * amplitude(plan.airSideGain) * settings.width : 1;
    result.error = writeMasteringWav(render, rate, outputPath);
    return result;
}
