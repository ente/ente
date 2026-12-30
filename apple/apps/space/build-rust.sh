#!/bin/bash
set -euo pipefail

crate="${1:-space}"
case "$crate" in
    space)
        package=ente-space-uniffi
        lib=libspace.a
        out_dir=space-rust
        ;;
    notifications)
        package=ente-space-notifications-uniffi
        lib=libspace_notifications.a
        out_dir=space-notification-rust
        ;;
    *)
        echo "Unsupported crate: $crate" >&2
        exit 1
        ;;
esac

repo_root=$(cd "$SRCROOT/../../.." && pwd)
export PATH="${CARGO_HOME:-$HOME/.cargo}/bin:$PATH"
target_dir="${CARGO_TARGET_DIR:-$repo_root/rust/target}"
output="$BUILT_PRODUCTS_DIR/$out_dir"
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
    cargo build --locked -p "$package" --target "$target" --target-dir "$target_dir" --profile "$profile"
    cp "$target_dir/$target/$directory/$lib" "$output/$arch.a"
    libraries+=("$output/$arch.a")
done
lipo -create "${libraries[@]}" -output "$output/$lib"
