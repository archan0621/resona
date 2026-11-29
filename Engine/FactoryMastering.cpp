#include "FactoryMastering.hpp"
#include "MasteringInternal.hpp"
#include "WavReaderInternal.hpp"

#include <Accelerate/Accelerate.h>
#include <numeric>

namespace {
constexpr double margin = -1.05;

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
    double target{};
    double limiterHeadroom{};
    double maxLift{};
    double attackAccent{};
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

FactoryPlan makePlan(FactoryPreset preset, const SourceStats& s, int rate)
{
    const auto& tone = s.tone;
    FactoryPlan plan;
    plan.dsp = {
        .lowFrequency = 85, .midFrequency = std::clamp(tone.mudFrequency, 180.0, 360.0),
        .midQ = 0.85, .highFrequency = std::min(5600.0, rate * 0.39),
        .threshold = std::clamp(s.loud + 3, -35.0, -5.0), .ratio = 1, .attackMs = 25, .releaseMs = 145,
        .ceiling = margin, .stereoWidth = 100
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
        dsp.midGain = -bodyCorrection;
        dsp.highGain = std::clamp((0.065 - tone.highShare) * 26, 0.0, 1.5);
        plan.dynamicLow = lowVariation * 0.75;
        break;
    case preserve:
        plan.target = -14.0;
        plan.limiterHeadroom = 0;  // Level matching with the original envelope intact.
        break;
    case quietLift:
        plan.target = -11.2;
        plan.limiterHeadroom = 1.2;
        dsp.midGain = -bodyCorrection * 0.65;
        dsp.attackMs = 16;
        dsp.releaseMs = 110;
        plan.maxLift = detailRoom;
        break;
    case snap:
        plan.target = -12.5;
        plan.limiterHeadroom = 0.25;
        plan.attackAccent = std::clamp(4.4 - (s.transientCrest - 9) * 0.23, 2.2, 4.8);
        dsp.lowFrequency = 110;
        dsp.lowGain = tone.bassShare < 0.3 ? 1.0 : 0.20;
        plan.presenceGain = 1.05;
        plan.dynamicLow = lowVariation;
        break;
    case weight:
        dsp.lowFrequency = 70;
        dsp.lowGain = std::clamp((0.42 - tone.bassShare) * 7, 0.0, 2.2);
        if (tone.subShare > 0.19)
            dsp.lowGain = 0;
        dsp.midFrequency = 126;
        dsp.midQ = 0.85;
        dsp.midGain = std::clamp(3.6 - (tone.bassShare - 0.25) * 10, 0.75, 4.2);
        plan.dynamicLow = lowVariation;
        plan.bassSide = tone.wideBass > -9 ? 0.80 : 1;
        break;
    case open: {
        // A dark mix can take a broad shelf. Back off as the input already contains more high-band energy.
        const auto airRoom = std::clamp((0.14 - tone.highShare) / 0.12, 0.0, 1.0);
        plan.target = -9.2;
        plan.limiterHeadroom = 2.8;
        dsp.lowFrequency = 54;
        dsp.lowGain = std::clamp(1.8 + (0.43 - tone.bassShare) * 14, 0.0, 3.0)
                    * std::clamp(1 - tone.subShare * 4, 0.0, 1.0);
        dsp.midGain = -std::clamp(1.6 + bodyCorrection * 0.8, 1.6, 3.0);
        dsp.midQ = 0.65;
        dsp.highFrequency = std::min(3900.0, rate * 0.39);
        dsp.highGain = 0.6 + airRoom * 8.6;
        plan.presenceGain = std::clamp((1.0 - tone.presenceContrast) * 0.25, 0.0, 1.35);
        plan.dynamicHigh = edgeVariation;
        if (s.sideToMid < -7)
            plan.upperSide = 1 + airRoom * 0.14;
        dsp.attackMs = 16;
        dsp.releaseMs = 110;
        plan.maxLift = std::min(9.0, detailRoom * 0.90);
        break;
    }
    case warm:
        dsp.highFrequency = std::min(3100.0, rate * 0.39);
        dsp.highGain = -std::clamp(2.1 + tone.highShare * 10, 2.1, 4.0);
        dsp.midFrequency = 280;
        dsp.midQ = 0.60;
        dsp.midGain = std::clamp(2.0 - bodyCorrection, 0.4, 2.0);
        plan.dynamicHigh = edgeVariation * 0.8;
        break;
    case wide:
        plan.upperSide = 1 + 0.58 * std::clamp((-4 - s.sideToMid) / 9, 0.0, 1.0);
        if (s.sideToMid < -32)
            plan.upperSide = 1.18;
        plan.bassSide = tone.wideBass > -10 ? 0.83 : 1;
        break;
    case center:
        plan.upperSide = s.sideToMid < -23 ? 0.83 : 0.54;
        plan.bassSide = tone.wideBass < -20 ? 0.92 : 0.55;
        plan.presenceGain = 0.45;
        break;
    case dense:
        plan.target = -9.5;
        plan.limiterHeadroom = 2.8;
        dsp.threshold = std::clamp(s.loud - 3.0, -42.0, -5.0);
        dsp.ratio = s.transientCrest > 12 ? 3.4 : 2.8;
        dsp.attackMs = 10;
        dsp.releaseMs = 150;
        dsp.midGain = -bodyCorrection * 0.85;
        plan.dynamicLow = lowVariation * 0.75;
        plan.dynamicHigh = edgeVariation * 0.5;
        plan.maxLift = std::clamp((s.loud - s.quiet - 5) * 0.26, 0.0, 3.5);
        break;
    case switchTest:
        plan.target = -14;
        break;
    case presetCount:
        break;
    }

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

void shapeAttacks(juce::AudioBuffer<float>& audio, int rate, double loudLevel, double amount)
{
    if (amount <= 0)
        return;

    const auto coefficient = [rate](double seconds) { return std::exp(-1 / (rate * seconds)); };
    const double fastAttack = coefficient(0.0008), fastRelease = coefficient(0.007);
    const double bodyAttack = coefficient(0.028), bodyRelease = coefficient(0.105);
    const double trigger = amplitude(std::clamp(loudLevel - 15, -60.0, -12.0));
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
            const double active = std::clamp(edge / trigger - 1, 0.0, 1.0);
            const double accent = amount * active * std::clamp((onset - 1.0) / 5.0, 0.0, 1.0);
            step = (amplitude(accent) - gain) / interval;
        }
        gain += step;
        left[frame] *= gain;
        if (right)
            right[frame] *= gain;
    }
}

void shapeStereo(juce::AudioBuffer<float>& audio, int rate, const FactoryPlan& plan)
{
    if (audio.getNumChannels() != 2 || (plan.upperSide == 1 && plan.bassSide == 1))
        return;
    juce::dsp::IIR::Filter<float> bass(MasteringEQ::makeLowPass(rate, 145.0f));
    auto* left = audio.getWritePointer(0);
    auto* right = audio.getWritePointer(1);
    for (int i = 0; i < audio.getNumSamples(); ++i) {
        const float mid = (left[i] + right[i]) * 0.5f;
        const float side = (left[i] - right[i]) * 0.5f;
        const float low = bass.processSample(side);
        // Change only the Side signal so the center signal survives mono summing.
        const float shaped = static_cast<float>(side * plan.upperSide + low * (plan.bassSide - plan.upperSide));
        left[i] = mid + shaped;
        right[i] = mid - shaped;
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
    const auto wav = openWav(path);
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
    return session.release();
}

void resonaCloseFactorySession(ResonaFactorySession* session)
{
    delete session;
}

ResonaFactoryRender resonaRenderFactory(const ResonaFactorySession* session, int profile, const char* outputPath)
{
    ResonaFactoryRender result;
    if (!session || profile < 0 || profile >= presetCount) {
        result.error = "Choose an available preset.";
        return result;
    }
    const juce::ScopedNoDenormals noDenormals;
    const auto rate = session->rate;
    const auto& stats = session->stats;
    const auto plan = makePlan(static_cast<FactoryPreset>(profile), stats, rate);
    juce::AudioBuffer<float> render;
    render.makeCopyOf(session->source);

    if (profile == switchTest) {
        applySwitchTest(render, rate, stats.meter.integrated);
    } else {
        result.dynamicLowCut = tameBand(render, session->source, rate, stats.tone.mudFrequency, plan.dynamicLow);
        result.dynamicHighCut = tameBand(render, session->source, rate, stats.tone.edgeFrequency, plan.dynamicHigh);
        applyMasteringBody(render, rate, plan.dsp);
        addPresence(render, rate, plan);
        shapeAttacks(render, rate, stats.loud, plan.attackAccent);
        shapeStereo(render, rate, plan);
    }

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
    if (result.output.truePeak > margin) {
        render.applyGain(amplitude(margin - result.output.truePeak));
        result.output = measureMasteringLoudness(render, rate);
    }
    if (!std::isfinite(result.output.truePeak) || result.output.truePeak > -1.0) {
        result.error = "The master failed the final true-peak check.";
        return result;
    }
    result.quietLift = plan.maxLift;
    result.sideAboveBass = render.getNumChannels() == 2 ? plan.upperSide : 1;
    result.error = writeMasteringWav(render, rate, outputPath);
    return result;
}
