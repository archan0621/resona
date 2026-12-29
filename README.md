# Resona — A native macOS DAW

Write a MIDI part, move a chorus with its audio and tempo changes, then compare ten masters at matched loudness. Resona is a digital audio workstation for Mac that I'm building for my own music.

[![Documentation](https://img.shields.io/badge/Docs-Resona-2e5650)](https://archan0621.github.io/resona/)
[![Build from source](https://img.shields.io/badge/macOS-14%2B-24272c)](https://archan0621.github.io/resona/getting-started/)
[![Swift](https://img.shields.io/badge/Swift-6-d7502d)](App/)
[![C++](https://img.shields.io/badge/C%2B%2B-20-535193)](Engine/)

[![Resona arrangement diagram. Moving A after B and C preserves the duration of all three sections at different tempos.](docs/assets/arrangement.svg)](https://archan0621.github.io/resona/#example)

[Getting started](https://archan0621.github.io/resona/getting-started/) · [MIDI and arrangement](https://archan0621.github.io/resona/arrangement/) · [Mastering guide](https://archan0621.github.io/resona/mastering/) · [Engine notes](https://archan0621.github.io/resona/engine/)

## Build on a Mac

Resona is in development. Build it from source with Git and a recent Xcode that includes Swift 6 and the macOS 27 SDK. The app targets macOS 14 and later.

```bash
git clone https://github.com/archan0621/resona.git
cd resona
./Scripts/bootstrap.sh
open Resona.xcodeproj
```

The [bootstrap script](Scripts/bootstrap.sh) downloads JUCE 9.0.6 and libebur128 1.2.6 into `Vendor/` and checks their revisions. In Xcode, select the **Resona** scheme and **My Mac**, then press **⌘R**.

## Try a blind comparison

1. Press **⌘2** for **Auto Master** and drop in a mono or stereo WAV.
2. Choose a sound, then open **Compare → Blind A/B with Original**.
3. Switch with **A** and **B**. Resona matches loudness and hides the names until you choose **Reveal**.
4. Check the selected preset before exporting a 24-bit WAV. If you pick the original, Resona keeps the previous master as the export choice.

## Four workspaces

| Shortcut | Workspace | What you can do |
| --- | --- | --- |
| ⌘1 | [MIDI](https://archan0621.github.io/resona/arrangement/) | Record MIDI, recover recent playing with Flashback Capture, edit the piano roll or score, and generate drum, bass and keyboard parts. Arrange audio alongside MIDI and export stems, PDF or MusicXML. |
| ⌘2 | [Auto Master](https://archan0621.github.io/resona/mastering/#blind) | Compare ten presets, adjust tone and stereo width, set a loudness target and inspect true peak. |
| ⌘3 | [Compare](https://archan0621.github.io/resona/mastering/#compare) | Align the original mix and mastered WAV of the same song. Estimate a reusable preset and inspect the error after rendering it on that song. |
| ⌘4 | [Master](https://archan0621.github.io/resona/mastering/#manual) | Load a saved preset or set EQ, dynamics, stereo width and output ceiling by hand. |

The sampler loads SoundFont and DLS instruments. Mixer channels accept compatible stereo Audio Unit effects. For recorded vocals or guitar, import an existing audio file. Session Player uses musical rules to generate editable MIDI.

## Inside the engine

- [Arrangement edits](App/SongSection.swift) move tempo, meter, key changes, markers, chords, MIDI and audio together. [SectionRenderTests](Tests/SectionRenderTests.swift) compares each stereo sample after moving, copying, deleting and reopening sections.
- [Session Player](App/SessionArrangement.swift) checks whether it can reproduce a linked bass or keyboard part before updating it for new chords. It preserves notes you edited by hand.
- [WAV comparison](Engine/Comparison.cpp) aligns the recordings, [fits a preset](Engine/PresetFit.cpp) and measures the difference from the reference. The estimate cannot identify the original plug-in chain.

Run the XCTest suite from the repository root after bootstrapping.

```bash
xcodebuild test -project Resona.xcodeproj -scheme Resona -destination 'platform=macOS'
```

[Browse tests](Tests/) · [Report a reproducible issue](https://github.com/archan0621/resona/issues/new)
