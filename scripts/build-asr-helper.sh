#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
compiler="${LILLO_SWIFT_BIN:-}"
if test -z "$compiler"; then
  for candidate in /opt/homebrew/Cellar/swift/*/Swift-*.xctoolchain/usr/bin/swift; do
    test ! -x "$candidate" || compiler="$candidate"
  done
fi
test -n "$compiler" || compiler="$(command -v swift)"
exec "$compiler" build --package-path asr-helper --build-system native --disable-index-store --jobs 2 -c release --product lillo-asr \
  -Xswiftc -file-prefix-map -Xswiftc "$PWD/asr-helper=/build" -Xcc "-ffile-prefix-map=$PWD/asr-helper=/build"
