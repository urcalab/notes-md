#!/bin/zsh
# Builds Frameworks/HarperCore.xcframework for macOS (arm64), iOS (arm64), and iOS Simulator (arm64).
set -euo pipefail
cd "${0:A:h}/HarperBridge"

TARGETS=(
  aarch64-apple-darwin
  aarch64-apple-ios
  aarch64-apple-ios-sim
)

for target in "${TARGETS[@]}"; do
  cargo build --release --offline --target "$target"
done

OUT="../../Frameworks/HarperCore.xcframework"
rm -rf "$OUT"
mkdir -p "$(dirname "$OUT")"

xcodebuild -create-xcframework \
  -library "target/aarch64-apple-darwin/release/libharper_bridge.a" -headers include \
  -library "target/aarch64-apple-ios/release/libharper_bridge.a" -headers include \
  -library "target/aarch64-apple-ios-sim/release/libharper_bridge.a" -headers include \
  -output "$OUT"

echo "Built $OUT ($(du -sh "$OUT" | cut -f1))"
