# Resona

Resona is a macOS app for comparing an original mix with a mastered WAV. Open the two files to inspect their sample rate, bit depth, channel count, and duration.

## Build

Run `./Scripts/bootstrap.sh` to fetch the pinned JUCE source. Open `Resona.xcodeproj` in Xcode, select the **Resona** scheme and **My Mac**, and build. Run **Product → Test** to verify the WAV reader.
