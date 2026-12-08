#!/bin/zsh
# Builds two test tools in build/: audiorender (renders the saver's sound to a .wav, no speakers needed) and
# audioplaytest (plays it quietly for a while and checks it stays in step with the scene clock).
set -e
cd "${0:A:h}"
mkdir -p build
SCENE=(Sources/Support.swift Sources/Nature.swift Sources/Buildings.swift Sources/Santa.swift Sources/ChristmasScene.swift)
swiftc -O -module-name AudioRender -target arm64-apple-macos14.0 -framework Accelerate \
  $SCENE Live/JourneySynth.swift Tools/audiorender/main.swift -o build/audiorender
swiftc -O -module-name AudioPlayTest -target arm64-apple-macos14.0 -framework Accelerate -framework AVFoundation -framework ScreenSaver -framework QuartzCore \
  $SCENE Live/JourneySynth.swift Live/LiveAudio.swift Tools/audioplaytest/main.swift -o build/audioplaytest
echo "Built build/audiorender and build/audioplaytest"
