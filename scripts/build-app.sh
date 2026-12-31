#!/bin/bash
# Builds "Lillo Source.app" in .build/app, with its speech engines and model.
# It keeps its own name, identity and data folder, so it can sit beside the
# downloaded Lillo. This script never opens, installs or uploads anything.
set -euo pipefail
cd "$(dirname "$0")/.."

# "-" signs for this Mac only. macOS then asks for permissions again after each
# build. Set LILLO_SIGNING_IDENTITY to your own certificate to keep them.
identity="${LILLO_SIGNING_IDENTITY:--}"
bundle="$PWD/.build/app/Lillo Source.app"
contents="$bundle/Contents"
artwork="$PWD/sources/lillonative/resources"

model="${LILLO_STREAMING_MODEL:-$PWD/handy-stream-helper/models/parakeet-unified-q8.gguf}"
model_sha=4b50b6dd862bf6e346929aaf4f5eaacec003bfa3f56462d6c874b41ef2f38795
model_url=https://huggingface.co/handy-computer/parakeet-unified-en-0.6b-gguf/resolve/7e948f21b7bdbac698d3318db9d350f1096f3b6c/parakeet-unified-en-0.6b-Q8_0.gguf
if [[ ! -s "$model" ]]; then
  if [[ -n "${LILLO_STREAMING_MODEL:-}" ]]; then echo "No model at $model" >&2; exit 1; fi
  echo 'Downloading the speech model (731 MB)…'
  curl --fail --location --continue-at - --output "$model.part" "$model_url"
  mv "$model.part" "$model"
fi
if [[ "$(shasum -a 256 "$model" | awk '{print $1}')" != "$model_sha" ]]; then
  echo "The speech model doesn't match its expected checksum. Delete $model and try again." >&2
  exit 1
fi

bash scripts/swift-native.sh build -c release --product LilloNative --jobs 2 -Xswiftc -file-prefix-map -Xswiftc "$PWD=/build"
bash scripts/build-asr-helper.sh
bash scripts/build-handy-stream-helper.sh

rm -rf "$bundle"
mkdir -p "$contents/MacOS" "$contents/Resources/"{Models,Fonts,mcp,ThirdPartyLicenses}
cp packaging/Info.plist "$contents/Info.plist"
cp .build/release/LilloNative "$contents/MacOS/LilloNative"
cp asr-helper/.build/release/lillo-asr "$contents/MacOS/lillo-asr"
cp handy-stream-helper/target/release/lillo-handy-stream-helper "$contents/MacOS/"
# FluidAudio looks for its resources beside the executable.
fluid="$contents/MacOS/FluidAudio_FluidAudio.bundle"
cp -R asr-helper/.build/release/FluidAudio_FluidAudio.bundle "$fluid"
chmod -R u+w "$fluid"
cp packaging/FluidAudio-Info.plist "$fluid/Info.plist"

cp "$model" "$contents/Resources/Models/parakeet-unified-q8.gguf"
cp "$artwork"/{inter-variable.ttf,inter-ofl.txt,lt-museum-light.ttf,lt-museum-license.txt} "$contents/Resources/Fonts/"
cp "$artwork"/*.{svg,webp,png,wav} "$contents/Resources/"
cp mcp/{lillo,connect}.py "$contents/Resources/mcp/"

licences="$contents/Resources/ThirdPartyLicenses"
cp LICENSE "$contents/Resources/LICENSE"
cp notices/* handy-stream-helper/licenses/* "$licences/"
cp asr-helper/.build/checkouts/FluidAudio/LICENSE "$licences/FluidAudio-LICENSE"
cp -R asr-helper/.build/checkouts/FluidAudio/ThirdPartyLicenses/. "$licences/"
chmod -R u+w "$licences"

iconset="$PWD/.build/lillo.iconset"
/usr/bin/swift scripts/prepare-app-icons.swift "$artwork/lillo-icon-dark.png" "$artwork/lillo-icon-light.png" "$iconset" "$contents/Resources"
iconutil -c icns "$iconset" -o "$contents/Resources/icon.icns"

# The hardened runtime makes macOS refuse code injected into an app that holds
# microphone and typing access.
sign=(codesign --force --timestamp=none --options runtime --sign "$identity")
codesign --force --sign "$identity" "$fluid"
"${sign[@]}" "$contents/MacOS/lillo-asr"
"${sign[@]}" "$contents/MacOS/lillo-handy-stream-helper"
"${sign[@]}" --entitlements packaging/lillo.entitlements "$bundle"
codesign --verify --deep --strict "$bundle"
printf '\nBuilt %s\n' "$bundle"
