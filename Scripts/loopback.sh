#!/bin/bash
set -eu
dir=$(mktemp -d)
.build/server/bin/python .build/server/bin/smbserver.py -ip 127.0.0.1 -port 15445 -smb2support frames "$dir" >.build/loopback.log 2>&1 &
pid=$!
cleanup() {
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  rm -rf "$dir"
}
trap cleanup EXIT
sleep 2
kill -0 "$pid"
export TEST_SHARE="$dir"
"$@"
