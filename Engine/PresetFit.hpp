#ifndef RESONA_PRESET_FIT_HPP
#define RESONA_PRESET_FIT_HPP

#include "Comparison.hpp"
#include "MasteringInternal.hpp"

void fitMasteringPreset(ResonaComparison& result, double sourceRate,
                        const std::vector<LevelWindow>& original, const std::vector<LevelWindow>& reference);

#endif
