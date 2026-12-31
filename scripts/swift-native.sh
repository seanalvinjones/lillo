#!/usr/bin/env bash
set -euo pipefail

NATIVE_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
NATIVE_SWIFT="${LILLO_SWIFT_BIN:-}"
if [[ -z "$NATIVE_SWIFT" ]]; then
  for candidate in /opt/homebrew/Cellar/swift/*/Swift-*.xctoolchain/usr/bin/swift; do
    [[ -x "$candidate" ]] && NATIVE_SWIFT="$candidate"
  done
fi
if [[ -z "$NATIVE_SWIFT" ]]; then NATIVE_SWIFT="$(command -v swift)"; fi
if [[ ! -x "$NATIVE_SWIFT" ]]; then echo "Swift compiler is unavailable" >&2; exit 1; fi
NATIVE_COMMAND="${1:-build}"
if [[ $# -gt 0 ]]; then shift; fi
# Some standalone Command Line Tools ship the macOS 27 SwiftUI interface
# without its State macro plugin. Prefer the matching macOS 26 SDK if present.
sdk="${LILLO_SDK_PATH:-$(xcode-select -p)/SDKs/MacOSX26.sdk}"
if [[ -d "$sdk" ]]; then
  export SDKROOT="$sdk"
  set -- --sdk "$sdk" "$@"
elif [[ -n "${LILLO_SDK_PATH:-}" ]]; then
  echo "LILLO_SDK_PATH must point to a macOS SDK" >&2
  exit 1
fi
case "$NATIVE_COMMAND" in
  build|run) exec "$NATIVE_SWIFT" "$NATIVE_COMMAND" --package-path "$NATIVE_ROOT" --build-system native --disable-index-store "$@" ;;
  test) exec "$NATIVE_SWIFT" test --package-path "$NATIVE_ROOT" --build-system native --disable-index-store --disable-xctest --enable-swift-testing "$@" ;;
  *) echo "Use build, test or run" >&2; exit 2 ;;
esac
