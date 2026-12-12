#ifndef RESONA_FACTORY_MASTERING_HPP
#define RESONA_FACTORY_MASTERING_HPP

#include "Mastering.hpp"

struct ResonaFactorySession;

struct ResonaFactoryInfo {
    std::string error;
    ResonaLoudness source{};
    int recommended{};
    double quietContrast{};
    double highShare{};
};

struct ResonaFactorySettings {
    double intensity{1};
    double ceiling{-1};
    bool overrideTarget{};
    double targetLUFS{};
    double bassDB{};
    double midDB{};
    double trebleDB{};
    double width{1};
    double bassHz{100};
    double midHz{1000};
    double trebleHz{8000};
};

struct ResonaFactoryRender {
    std::string error;
    ResonaLoudness output{};
    double limiterReduction{};
    double dynamicLowCut{};
    double dynamicHighCut{};
    double quietLift{};
    double highSideScale{};
    double targetLUFS{};
};

ResonaFactorySession* resonaOpenFactorySession(const char* path, ResonaFactoryInfo& info);
void resonaCloseFactorySession(ResonaFactorySession* session);
ResonaFactoryRender resonaRenderFactory(const ResonaFactorySession* session, int profile, const char* outputPath);
std::string resonaValidateFactorySettings(ResonaFactorySettings settings);
// Combined trim gain in dB at logarithmic frequencies from 20 Hz to min(20 kHz, 0.49 * rate).
std::vector<double> resonaFactoryEQCurve(ResonaFactorySettings settings, int rate, int count);
ResonaFactoryRender resonaRenderFactoryConfigured(const ResonaFactorySession* session, int profile,
                                                  const char* outputPath, ResonaFactorySettings settings);

#endif
