#!/usr/bin/env bash
set -euo pipefail

[[ $# -eq 3 ]] || { echo "usage: $(basename "$0") <ndk-toolchain> <min-sdk> <out-dir>" >&2; exit 1; }
toolchain=$1
min_sdk=$2
out=$3
rust=$(cd "$(dirname "$0")/../../../../../rust" && pwd)
target_dir=${CARGO_TARGET_DIR:-$rust/target}

export PATH="${CARGO_HOME:-$HOME/.cargo}/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
export CARGO_PROFILE_RELEASE_OPT_LEVEL=s CARGO_PROFILE_RELEASE_LTO=true CARGO_PROFILE_RELEASE_CODEGEN_UNITS=1 \
    CARGO_PROFILE_RELEASE_STRIP=symbols

cd "$rust"
rm -rf "$out"
for pair in arm64-v8a:aarch64-linux-android armeabi-v7a:armv7-linux-androideabi x86_64:x86_64-linux-android; do
    abi=${pair%%:*}
    target=${pair#*:}
    rustup target add "$target"
    linker=CARGO_TARGET_$(echo "${target//-/_}" | tr '[:lower:]' '[:upper:]')_LINKER
    env "$linker=$toolchain/bin/${target/armv7/armv7a}$min_sdk-clang" \
        cargo rustc --locked --release -p ente-auth-watch-uniffi --lib --crate-type cdylib --target "$target"
    mkdir -p "$out/$abi"
    cp "$target_dir/$target/release/libente_auth_watch.so" "$out/$abi/"
done
