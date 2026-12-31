#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source_root="$PWD/handy-stream-helper"
export RUSTFLAGS="--remap-path-prefix=$source_root=/build --remap-path-prefix=$HOME/.cargo=/cargo --remap-path-prefix=$HOME/.rustup=/rustup"
export CFLAGS="-ffile-prefix-map=$source_root=/build -ffile-prefix-map=$HOME/.cargo=/cargo"
export CXXFLAGS="$CFLAGS" OBJCFLAGS="$CFLAGS"
exec cargo build --locked --release --jobs 2 --manifest-path handy-stream-helper/Cargo.toml
