#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$HOME/.cargo/bin:$PATH" IPHONEOS_DEPLOYMENT_TARGET=16.0 MACOSX_DEPLOYMENT_TARGET=13.0
mkdir -p .build
toolchain=1.100.1
if rustc +stable --version 2>/dev/null | grep -q '^rustc 1.100.1 '; then toolchain=stable; fi
args=()
for target in aarch64-apple-ios aarch64-apple-ios-sim aarch64-apple-darwin; do
  cargo +"$toolchain" build --manifest-path Native/Cargo.toml --locked --release --target "$target"
  args+=(-library "$PWD/Native/target/$target/release/liboxiworker.a" -headers "$PWD/Native/include")
done
mkdir -p Frameworks
rm -rf .build/Oxi.xcframework
xcodebuild -create-xcframework "${args[@]}" -output .build/Oxi.xcframework
rm -rf Frameworks/Oxi.xcframework
mv .build/Oxi.xcframework Frameworks/
