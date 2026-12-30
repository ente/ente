#!/usr/bin/env bash
set -euo pipefail
export PATH="${CARGO_HOME:-$HOME/.cargo}/bin:$PATH"

repo_root=$(cd "$(dirname "$0")/../../.." && pwd)
abi=${1:?Pass arm64-v8a or x86_64}
output=${2:?Pass the output directory}
ndk=${ANDROID_NDK_HOME:?Set ANDROID_NDK_HOME to the installed Android NDK}
case "$abi" in
    arm64-v8a) target=aarch64-linux-android ;;
    x86_64) target=x86_64-linux-android ;;
    *) echo "Unsupported Android ABI: $abi" >&2; exit 1 ;;
esac
case "$(uname -s)" in
    Darwin) host=darwin-x86_64 ;;
    Linux) host=linux-x86_64 ;;
    *) echo "Unsupported build host" >&2; exit 1 ;;
esac
toolchain="$ndk/toolchains/llvm/prebuilt/$host"
linker_key=CARGO_TARGET_$(echo "$target" | tr '[:lower:]-' '[:upper:]_')_LINKER
export CARGO_TARGET_DIR=${CARGO_TARGET_DIR:-$repo_root/rust/target}
cd "$repo_root/rust"
env "$linker_key=$toolchain/bin/${target}30-clang" \
    "CC_$target=$toolchain/bin/${target}30-clang" "AR_$target=$toolchain/bin/llvm-ar" \
    cargo build --locked --release -p ente-photos-lab-uniffi-unstable --target "$target"
lib="$CARGO_TARGET_DIR/$target/release/libphotos_lab_unstable.so"
symbols=$("$toolchain/bin/llvm-nm" -gD --defined-only "$lib")
grep -q "uniffi_accounts_fn_" <<< "$symbols" || {
    echo "error: Missing re-exported accounts UniFFI symbols in $lib" >&2
    exit 1
}
grep -q "uniffi_local_media_unstable_fn_" <<< "$symbols" || {
    echo "error: Missing re-exported local_media_unstable UniFFI symbols in $lib" >&2
    exit 1
}
grep -q "uniffi_photos_lab_unstable_fn_" <<< "$symbols" || {
    echo "error: Missing photos_lab_unstable UniFFI symbols in $lib" >&2
    exit 1
}
rm -rf "$output"
mkdir -p "$output/$abi"
cp "$lib" "$output/$abi/"
