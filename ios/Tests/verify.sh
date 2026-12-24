#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p .local/ios
xcrun --sdk iphonesimulator swiftc -target "$(uname -m)-apple-ios17.0-simulator" \
  -sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" \
  -Xcc -DACCELERATE_NEW_LAPACK ios/FormaLive/FaceRig.swift ios/FormaLive/Appearance.swift ios/FormaLive/Accessories.swift ios/FormaLive/Reconstruction.swift ios/Tests/main.swift -o .local/ios/verify
xcrun simctl spawn "${1:-booted}" "$PWD/.local/ios/verify" \
  "$PWD/ios/FormaLive/Resources/LiveRig.json" "$PWD/ios/FormaLive/Resources/LiveRig.bin" "$PWD"
