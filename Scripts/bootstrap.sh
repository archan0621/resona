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

ebur128_revision=67b33abe1558160ed76ada1322329b0e9e058b02 # v1.2.6
ebur128_dir=Vendor/libebur128

if [[ ! -d "$ebur128_dir" ]]; then
    git clone --depth 1 --branch v1.2.6 https://github.com/jiixyj/libebur128.git "$ebur128_dir"
fi

if [[ ! -f "$ebur128_dir/ebur128/ebur128.c" ]] ||
   [[ "$(git -C "$ebur128_dir" rev-parse HEAD)" != "$ebur128_revision" ]]; then
    echo "Expected libebur128 v1.2.6 ($ebur128_revision) in $ebur128_dir." >&2
    exit 1
fi
