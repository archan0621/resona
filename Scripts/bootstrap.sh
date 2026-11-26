#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."

juce_revision=654bdbc7a9db0dae90849b44abe91f339e9f0768 # 9.0.6
juce_dir=Vendor/JUCE

if [[ ! -d "$juce_dir" ]]; then
    mkdir -p Vendor
    git clone --depth 1 --branch 9.0.6 https://github.com/juce-framework/JUCE.git "$juce_dir"
fi

if [[ ! -f "$juce_dir/modules/juce_audio_formats/juce_audio_formats.h" ]] ||
   [[ "$(git -C "$juce_dir" rev-parse HEAD)" != "$juce_revision" ]]; then
    echo "Expected JUCE 9.0.6 ($juce_revision) in $juce_dir." >&2
    exit 1
fi

