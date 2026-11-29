#ifndef RESONA_COMPARISON_HPP
#define RESONA_COMPARISON_HPP

#include "Mastering.hpp"
#include <string>
#include <vector>

struct ResonaLevelPoint {
    double seconds;
    double original;
    double mastered;
};

struct ResonaBand {
    double lowHz;
    double highHz;
    double change;
    double originalPower;
    double timeSpread;
};

struct ResonaPresetCheck {
    bool available{};
    ResonaLoudness rendered{};
    double quietError{};
    double loudError{};
    double meanBandError{};
    double maxBandError{};
    double referenceStereoWidth{};
    double renderedStereoWidth{};
    double shortPeakError{};
    double shortStereoError{};
    std::vector<ResonaBand> bands;
};

struct ResonaComparison {
    std::string error;
    std::string alignmentIssue;
    ResonaLoudness originalLoudness{};
    ResonaLoudness masteredLoudness{};
    double offsetSeconds{};
    double overlapSeconds{};
    double correlation{};
    double rmsChange{};
    double crestChange{};
    double loudVsQuietGain{};
    double originalWidth{};
    double masteredWidth{};
    double originalStereoCorrelation{};
    double masteredStereoCorrelation{};
    bool hasPreset{};
    ResonaMasteringSettings preset{};
    ResonaPresetCheck presetCheck{};
    std::vector<ResonaLevelPoint> levels;
    std::vector<ResonaBand> bands;
};

ResonaComparison resonaCompareWavs(const char* originalPath, const char* masteredPath);

#endif
