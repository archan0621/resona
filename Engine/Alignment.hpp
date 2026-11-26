#ifndef RESONA_ALIGNMENT_HPP
#define RESONA_ALIGNMENT_HPP

#include <juce_audio_basics/juce_audio_basics.h>

struct Alignment {
    int originalStart{};
    int masteredStart{};
    int count{};
    double correlation{};
};

Alignment alignAudio(const juce::AudioBuffer<float>& original,
                     const juce::AudioBuffer<float>& mastered, int sampleRate);

#endif
