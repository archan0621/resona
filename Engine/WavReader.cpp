#include "WavReader.hpp"

#include <juce_audio_formats/juce_audio_formats.h>

ResonaWavInfo resonaInspectWav(const char* path)
{
    const juce::File file(juce::String::fromUTF8(path));
    auto stream = file.createInputStream();
    if (!stream)
        return {};

    juce::WavAudioFormat format;
    std::unique_ptr<juce::AudioFormatReader> reader(
        format.createReaderFor(stream.release(), true));
    if (!reader || reader->sampleRate <= 0 || reader->lengthInSamples <= 0
        || reader->numChannels == 0)
        return {};

    return {reader->sampleRate, reader->lengthInSamples,
            static_cast<int>(reader->numChannels), static_cast<int>(reader->bitsPerSample)};
}
