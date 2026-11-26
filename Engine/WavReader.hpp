#ifndef RESONA_WAV_READER_HPP
#define RESONA_WAV_READER_HPP

struct ResonaWavInfo {
    double sampleRate;
    long long sampleCount;
    int channelCount;
    int bitsPerSample;
};

// An unreadable WAV returns a zero sample rate.
ResonaWavInfo resonaInspectWav(const char* path);

#endif
