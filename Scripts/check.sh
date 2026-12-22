#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
swiftc -swift-version 5 -I Native/include -I SMB/include -import-objc-header Core/SMB.h Core/*.swift "$@"
