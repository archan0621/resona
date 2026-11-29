#ifndef RESONA_WAV_READER_INTERNAL_HPP
#define RESONA_WAV_READER_INTERNAL_HPP

#include <juce_audio_formats/juce_audio_formats.h>

std::unique_ptr<juce::AudioFormatReader> openWav(const char* path);
bool readWavSamples(juce::AudioFormatReader& reader, juce::AudioBuffer<float>& audio);

#endif
