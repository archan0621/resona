#ifndef RESONA_COMPARISON_HPP
#define RESONA_COMPARISON_HPP

#include <string>
#include <vector>

struct ResonaLoudness {
    double integrated;
    double truePeak;
    double range;
};

struct ResonaLevelPoint {
    double seconds;
    double original;
    double mastered;
};

struct ResonaBand {
    double lowHz;
    double highHz;
    double change;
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
    std::vector<ResonaLevelPoint> levels;
    std::vector<ResonaBand> bands;
};

ResonaComparison resonaCompareWavs(const char* originalPath, const char* masteredPath);

#endif
