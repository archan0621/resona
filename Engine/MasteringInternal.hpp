#ifndef RESONA_MASTERING_INTERNAL_HPP
#define RESONA_MASTERING_INTERNAL_HPP

#include "Mastering.hpp"

#include <array>
#include <juce_dsp/juce_dsp.h>

using MasteringEQ = juce::dsp::IIR::Coefficients<float>;

std::array<MasteringEQ::Ptr, 3> masteringEQ(double rate, const ResonaMasteringSettings& settings);

struct LevelWindow {
    double shortDb;
    double inputDb;
    double peakDb;
    double stereoWidthDb;
};

std::vector<LevelWindow> measureLevelWindows(const juce::AudioBuffer<float>& audio,
                                            int sampleRate, int start, int count);
std::vector<double> smoothedCurveGains(const std::vector<LevelWindow>& windows,
                                       const ResonaMasteringSettings& settings);
ResonaLoudness measureMasteringLoudness(const juce::AudioBuffer<float>& audio, int rate);
void applyMasteringBody(juce::AudioBuffer<float>& audio, double rate, const ResonaMasteringSettings& settings);
double applyMasteringOutput(juce::AudioBuffer<float>& audio, double rate, double gain, double ceiling);
void applyMastering(juce::AudioBuffer<float>& audio, double rate, const ResonaMasteringSettings& settings);
std::string writeMasteringWav(const juce::AudioBuffer<float>& audio, double rate, const char* outputPath);

#endif
