#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
export PATH="$PWD/.build/tools/bin:$HOME/.cargo/bin:$PATH"
export MACOSX_DEPLOYMENT_TARGET=14.0
[[ "$(oxipng --version)" == "oxipng 10.2.1" ]] || { echo "Run Scripts/setup.sh first"; exit 1; }
cargo build --manifest-path Native/Cargo.toml --locked --release
python3 Tests/fixtures.py .build/fixtures
clang -DHAVE_CONFIG_H -D_U_= -ISMB/include -ISMB/include/smb2 -ISMB/include/apple -ISMB/lib -dynamiclib SMB/lib/*.c -o .build/libsmb.dylib
Scripts/check.sh Tests/Runner.swift .build/libsmb.dylib Native/target/release/liboxiworker.a -o .build/tests
.build/tests
python3 Tests/race.py
if [ -x .build/server/bin/smbserver.py ]; then
  Scripts/loopback.sh .build/tests smb
  Scripts/loopback.sh python3 Tests/mixed.py
fi
