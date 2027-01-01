#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
export SDKROOT=macosx
mkdir -p .build
GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=tag.gpgSign GIT_CONFIG_VALUE_0=false swift test -j 4 >.build/owner-tests.log 2>&1
swift build -c release -j 4 >.build/owner-release.log 2>&1
scripts/bundle.sh release .build/release/TestFleet.app
codesign --force --deep --sign - .build/release/TestFleet.app
codesign --verify --deep --strict .build/release/TestFleet.app
