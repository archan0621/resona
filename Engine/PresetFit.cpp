#include "PresetFit.hpp"
#include "MasteringInternal.hpp"

namespace {
struct BandTarget {
    double frequency;
    double change;
    double power;
    double weight;
};

double responseDb(const std::array<MasteringEQ::Ptr, 3>& filters, double frequency, double rate)
{
    double response = 1;
    for (const auto& filter : filters) {
        if (filter)
            response *= filter->getMagnitudeForFrequency(frequency, rate);
    }
    return 20 * std::log10(std::max(1e-8, response));
}

double fitEqualizer(ResonaMasteringSettings& settings, const ResonaComparison& result, double rate)
{
    double strongest = 0;
    for (const auto& band : result.bands)
        strongest = std::max(strongest, band.originalPower);

    std::vector<BandTarget> targets;
    for (const auto& band : result.bands) {
        const double frequency = std::sqrt(band.lowHz * band.highHz);
        if (std::isfinite(band.change) && frequency < rate * 0.5
            && band.originalPower > strongest * 1e-5) {
            const auto stability = std::isfinite(band.timeSpread)
                ? 1 / (1 + band.timeSpread / 12) : 1.0;
            targets.push_back({frequency, band.change, band.originalPower,
                               stability * (0.25 + 0.75 * std::sqrt(band.originalPower / strongest))});
        }
    }
    if (targets.size() < 3)
        return 0;

    const auto error = [&](ResonaMasteringSettings candidate) {
        const auto filters = masteringEQ(rate, candidate);
        double weightedSum = 0, weightedSquareSum = 0, totalWeight = 0;
        for (const auto& target : targets) {
            const double residual = responseDb(filters, target.frequency, rate) - target.change;
            weightedSum += target.weight * residual;
            weightedSquareSum += target.weight * residual * residual;
            totalWeight += target.weight;
        }

        // The comparison removes overall gain. Fit the shape independently of any constant offset.
        const double mean = weightedSum / totalWeight;
        const double penalty = candidate.lowGain * candidate.lowGain + candidate.midGain * candidate.midGain
                             + candidate.highGain * candidate.highGain;
        return weightedSquareSum / totalWeight - mean * mean + 0.005 * penalty;
    };

    double best = error(settings);
    const auto tryValue = [&](double ResonaMasteringSettings::* field, double value) {
        auto candidate = settings;
        candidate.*field = value;
        const auto score = error(candidate);
        if (score < best) {
            best = score;
            settings = candidate;
        }
    };

    for (const double step : {4.0, 2.0, 1.0, 0.5}) {
        for (int pass = 0; pass < 3; ++pass) {
            for (const auto field : {&ResonaMasteringSettings::lowGain, &ResonaMasteringSettings::midGain,
                                     &ResonaMasteringSettings::highGain}) {
                const double current = settings.*field;
                tryValue(field, std::clamp(current - step, -12.0, 12.0));
                tryValue(field, std::clamp(current + step, -12.0, 12.0));
            }
        }
        for (const double frequency : {50.0, 90.0, 150.0, 250.0})
            tryValue(&ResonaMasteringSettings::lowFrequency, frequency);
        for (const double frequency : {160.0, 250.0, 350.0, 500.0, 750.0, 1000.0, 1500.0, 2500.0, 4000.0}) {
            if (frequency < rate * 0.48)
                tryValue(&ResonaMasteringSettings::midFrequency, frequency);
        }
        for (const double frequency : {2000.0, 3500.0, 6000.0, 10000.0, 14000.0}) {
            if (frequency < rate * 0.48)
                tryValue(&ResonaMasteringSettings::highFrequency, frequency);
        }
        for (const double q : {0.5, 0.8, 1.0, 1.4, 2.0})
            tryValue(&ResonaMasteringSettings::midQ, q);
    }

    const auto filters = masteringEQ(rate, settings);
    double inputPower = 0, outputPower = 0;
    for (const auto& target : targets) {
        inputPower += target.power;
        outputPower += target.power * std::pow(10, responseDb(filters, target.frequency, rate) / 10);
    }
    return 10 * std::log10(outputPower / inputPower);
}

double median(std::vector<double>& values)
{
    const auto middle = values.begin() + values.size() / 2;
    std::nth_element(values.begin(), middle, values.end());
    if (values.size() % 2 == 0)
        return (*std::max_element(values.begin(), middle) + *middle) / 2;
    return *middle;
}

double fitDynamics(ResonaMasteringSettings& settings, const ResonaComparison& result,
                   const std::vector<LevelWindow>& original, const std::vector<LevelWindow>& reference)
{
    const auto count = std::min(original.size(), reference.size());
    if (count < 10)
        return result.rmsChange;

    struct Bin {
        double levelSum{};
        std::vector<double> differences;
    };
    constexpr int binWidth = 5;
    constexpr int firstLevel = -80;
    std::array<Bin, 18> bins;
    const auto binIndex = [](double level) {
        return static_cast<int>(std::floor((level - firstLevel) / binWidth));
    };

    const auto loudest = std::max_element(original.begin(), original.end(),
        [](const auto& a, const auto& b) { return a.inputDb < b.inputDb; })->inputDb;
    const double floor = std::max(-80.0, loudest - 45.0);
    for (size_t i = 0; i < count; ++i) {
        const auto level = original[i].inputDb;
        const auto index = binIndex(level);
        if (level < floor || reference[i].inputDb < -80 || index < 0
            || static_cast<size_t>(index) >= bins.size())
            continue;

        auto& bin = bins[index];
        bin.levelSum += level;
        bin.differences.push_back(reference[i].inputDb - level);
    }

    const size_t minimumPerBin = std::clamp<size_t>(count / 800, 3, 12);
    std::vector<ResonaGainPoint> points;
    for (auto& bin : bins) {
        if (bin.differences.size() >= minimumPerBin)
            points.push_back({bin.levelSum / bin.differences.size(), median(bin.differences)});
    }
    if (points.size() < 2)
        return result.rmsChange;

    const auto [minimum, maximum] = std::minmax_element(points.begin(), points.end(),
        [](const auto& a, const auto& b) { return a.gainDb < b.gainDb; });
    if (maximum->gainDb - minimum->gainDb < 0.6)
        return result.rmsChange;

    const double baseGain = points.back().gainDb;
    for (auto& point : points)
        point.gainDb = std::clamp(point.gainDb - baseGain, -18.0, 18.0);
    settings.gainCurve = std::move(points);

    std::vector<double> weights(count);
    double totalWeight = 0;
    for (size_t i = 0; i < count; ++i) {
        const auto index = binIndex(original[i].inputDb);
        if (original[i].shortDb < floor || reference[i].shortDb < -80 || index < 0
            || static_cast<size_t>(index) >= bins.size())
            continue;
        const auto support = bins[index].differences.size();
        if (support >= minimumPerBin) {
            weights[i] = 1 / std::sqrt(static_cast<double>(support));
            if (reference[i].peakDb >= result.masteredLoudness.samplePeak - 0.5)
                weights[i] *= 0.5; // Leave peak management to the limiter.
            totalWeight += weights[i];
        }
    }

    if (totalWeight == 0)
        return baseGain;

    // Score the envelope against measured short-window gains. Candidates never render PCM.
    double best = std::numeric_limits<double>::infinity();
    double bestAttack = settings.attackMs, bestRelease = settings.releaseMs, bestBias = 0;
    for (const double attack : {20.0, 5.0, 10.0, 40.0, 80.0}) {
        for (const double release : {120.0, 25.0, 50.0, 80.0, 200.0, 400.0}) {
            settings.attackMs = attack;
            settings.releaseMs = release;
            const auto gains = smoothedCurveGains(original, settings);
            double bias = 0;
            for (size_t i = 0; i < count; ++i)
                bias += weights[i] * (reference[i].shortDb - original[i].shortDb - baseGain - gains[i]);
            bias = std::clamp(bias / totalWeight, -3.0, 3.0);

            double error = 0;
            for (size_t i = 0; i < count; ++i) {
                const double residual = std::abs(reference[i].shortDb - original[i].shortDb
                                                 - baseGain - gains[i] - bias);
                error += weights[i] * (residual <= 3 ? residual * residual : 6 * residual - 9);
            }
            if (error < best) {
                best = error;
                bestAttack = attack;
                bestRelease = release;
                bestBias = bias;
            }
        }
    }
    settings.attackMs = bestAttack;
    settings.releaseMs = bestRelease;
    return baseGain + bestBias;
}
}

void fitMasteringPreset(ResonaComparison& result, double sourceRate,
                        const std::vector<LevelWindow>& original, const std::vector<LevelWindow>& reference)
{
    if (!std::isfinite(result.originalLoudness.samplePeak)
        || !std::isfinite(result.masteredLoudness.samplePeak))
        return;

    auto settings = ResonaMasteringSettings{
        .lowFrequency = 90, .midFrequency = 750, .midQ = 1, .highFrequency = std::min(6000.0, sourceRate * 0.4),
        .threshold = -18, .ratio = 1, .attackMs = 20, .releaseMs = 120,
        .ceiling = std::clamp(result.masteredLoudness.samplePeak, -12.0, -0.1), .stereoWidth = 100
    };
    double widthGain = 0;
    if (std::isfinite(result.originalWidth) && std::isfinite(result.masteredWidth)
        && result.originalWidth > -60) {
        const auto ratio = std::pow(10, (result.masteredWidth - result.originalWidth) / 20);
        settings.stereoWidth = std::clamp(ratio * 100, 0.0, 300.0);
        const auto originalSidePower = std::pow(10, result.originalWidth / 10);
        const auto appliedRatio = settings.stereoWidth / 100;
        widthGain = 10 * std::log10((1 + originalSidePower * appliedRatio * appliedRatio) / (1 + originalSidePower));
    }
    const auto eqGain = fitEqualizer(settings, result, sourceRate);
    settings.outputGain = std::clamp(fitDynamics(settings, result, original, reference) - eqGain - widthGain, -24.0, 24.0);
    result.preset = settings;
    result.hasPreset = resonaValidateMastering(settings).empty();
}
