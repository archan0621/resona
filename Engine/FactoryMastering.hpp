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
ResonaFactoryRender resonaRenderFactoryConfigured(const ResonaFactorySession* session, int profile,
                                                  const char* outputPath, ResonaFactorySettings settings);

#endif
