#!/usr/bin/env bash
# Dump macro expansions with OUR iossim swift-frontend (same code as in-app) in a sim process,
# loading the re-tagged plugins + Apple's server from work/dist/macro-plugins/sim.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; D=$ROOT/work/dist/macro-plugins/sim
xcrun simctl spawn $(cat $ROOT/work/sim-udid) $ROOT/work/build/iossim/swift/bin/swift-frontend -frontend -typecheck \
  -primary-file $ROOT/samples/macros.swift -target arm64-apple-ios17.0-simulator \
  -sdk $ROOT/work/dist/slice/iphonesimulator -resource-dir $ROOT/work/dist/resource-dir \
  -module-name macros -swift-version 5 -parse-as-library -dump-macro-expansions \
  -module-cache-path $ROOT/work/expand/sim-cache \
  -in-process-plugin-server-path $D/libSwiftInProcPluginServer.dylib -plugin-path $D 2> $ROOT/work/expand/ours-sim.txt
echo ours-sim=$?
