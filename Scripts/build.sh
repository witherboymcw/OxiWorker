#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
sdk=${1:-iphoneos}
shift || :
dest=iOS
if [[ $sdk == macosx ]]; then dest=macOS; fi
if [[ $sdk == iphonesimulator ]]; then dest="iOS Simulator"; fi
xcodebuild -project OxiWorker.xcodeproj -scheme OxiWorker -destination "generic/platform=$dest" -derivedDataPath .build/Xcode -configuration Release CODE_SIGNING_ALLOWED=NO "$@" build
