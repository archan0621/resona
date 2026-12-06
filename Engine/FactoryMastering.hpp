#ifndef RESONA_FACTORY_MASTERING_HPP
#define RESONA_FACTORY_MASTERING_HPP

#include "Mastering.hpp"

struct ResonaFactorySession;

struct ResonaFactoryInfo {
    std::string error;
    ResonaLoudness source{};
    int recommended{};
};

struct ResonaFactoryRender {
    std::string error;
    ResonaLoudness output{};
    double limiterReduction{};
    double dynamicLowCut{};
    double dynamicHighCut{};
    double quietLift{};
    double highSideScale{};
};

ResonaFactorySession* resonaOpenFactorySession(const char* path, ResonaFactoryInfo& info);
void resonaCloseFactorySession(ResonaFactorySession* session);
ResonaFactoryRender resonaRenderFactory(const ResonaFactorySession* session, int profile, const char* outputPath);

#endif
