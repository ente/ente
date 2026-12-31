#!/bin/bash
set -euo pipefail

repo_root=$(cd "$SRCROOT/../../.." && pwd)
export PATH="${CARGO_HOME:-$HOME/.cargo}/bin:$PATH"
target_dir="${CARGO_TARGET_DIR:-$repo_root/rust/target}"
output="$BUILT_PRODUCTS_DIR/photos-lab-rust"
mkdir -p "$output"

profile=dev
directory=debug
if [[ "$CONFIGURATION" == Release ]]; then
    profile=release
    directory=release
fi

cd "$repo_root/rust"
libraries=()
for arch in $ARCHS; do
    case "$PLATFORM_NAME:$arch" in
        iphoneos:arm64) target=aarch64-apple-ios ;;
        iphonesimulator:arm64) target=aarch64-apple-ios-sim ;;
        iphonesimulator:x86_64) target=x86_64-apple-ios ;;
        *) echo "Unsupported iOS target: $PLATFORM_NAME/$arch" >&2; exit 1 ;;
    esac
    cargo build --locked -p ente-photos-lab-uniffi-unstable --target "$target" --target-dir "$target_dir" --profile "$profile"
    cp "$target_dir/$target/$directory/libphotos_lab_unstable.a" "$output/$arch.a"
    libraries+=("$output/$arch.a")
done
lipo -create "${libraries[@]}" -output "$output/libphotos_lab_unstable.a"
