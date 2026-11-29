#ifndef RESONA_MASTERING_HPP
#define RESONA_MASTERING_HPP

#include <string>
#include <vector>

struct ResonaLoudness {
    double integrated;
    double truePeak;
    double range;
    double samplePeak;
};

struct ResonaGainPoint {
    double levelDb;
    double gainDb;
};

struct ResonaMasteringSettings {
    double lowFrequency;
    double lowGain;
    double midFrequency;
    double midGain;
    double midQ;
    double highFrequency;
    double highGain;
    double threshold;
    double ratio;
    double attackMs;
    double releaseMs;
    double outputGain;
    double ceiling;
    double stereoWidth;
    std::vector<ResonaGainPoint> gainCurve;
};

std::string resonaValidateMastering(ResonaMasteringSettings settings);

// Returns an empty string on success. The output path must be a new file.
std::string resonaRenderMaster(const char* sourcePath, const char* outputPath,
                               ResonaMasteringSettings settings);

#endif
