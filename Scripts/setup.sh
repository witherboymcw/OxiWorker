#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
xcodebuild -version
xcrun --sdk iphoneos --show-sdk-path
export PATH="$HOME/.cargo/bin:$PATH"
if ! command -v rustup >/dev/null; then
  curl -fsSL https://sh.rustup.rs -o .build/rustup-init.sh
  RUSTUP_INIT_SKIP_PATH_CHECK=yes sh .build/rustup-init.sh -y --profile minimal --no-modify-path --default-toolchain 1.100.1
fi
if rustc +stable --version 2>/dev/null | grep -q '^rustc 1.100.1 '; then
  toolchain=stable
else
  toolchain=1.100.1
  rustup toolchain install "$toolchain" --profile minimal
fi
rustup target add --toolchain "$toolchain" aarch64-apple-ios aarch64-apple-ios-sim aarch64-apple-darwin
cargo +"$toolchain" fetch --locked --manifest-path Native/Cargo.toml
if ! command -v xcodegen >/dev/null; then brew install xcodegen; fi
if ! command -v oxipng >/dev/null || [[ "$(oxipng --version)" != "oxipng 10.2.1" ]]; then
  cargo +"$toolchain" install --root "$PWD/.build/tools" oxipng --version '=10.2.1' --locked
fi
if [[ ${1:-} == --smb-tests ]]; then
  python3 -m venv .build/server
  .build/server/bin/pip install impacket==0.13.1
fi
