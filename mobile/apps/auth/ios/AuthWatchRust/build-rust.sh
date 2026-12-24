#!/bin/sh
set -eu

TOOLCHAIN=nightly-2026-11-28

POD_DIR=$(cd "$(dirname "$0")" && pwd)
RUST_DIR=$(cd "$POD_DIR/../../../../../rust" && pwd)
OUT_DIR="$PODS_CONFIGURATION_BUILD_DIR/ente_auth_watch_uniffi"
LIB=libente_auth_watch.a

export PATH="${CARGO_HOME:-$HOME/.cargo}/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"

for file in ente_auth_watch.swift ente_auth_watchFFI.h; do
    if [ -n "${PODS_TARGET_SRCROOT:-}" ] && [ ! -f "$POD_DIR/Generated/$file" ]; then
        echo "error: missing $POD_DIR/Generated/$file" >&2
        echo "  run: (cd $RUST_DIR && cargo codegen frb auth), then pod install" >&2
        exit 1
    fi
done

rustup component list --toolchain "$TOOLCHAIN" --installed 2>/dev/null | grep -qx rust-src \
    || rustup toolchain install "$TOOLCHAIN" --profile minimal --component rust-src

case "$CONFIGURATION" in
    Debug*) profile=debug; release_flag= ;;
    *) profile=release; release_flag=--release ;;
esac

libs=

for arch in $ARCHS; do
    case "$PLATFORM_NAME:$arch" in
        watchos:arm64_32) target=arm64_32-apple-watchos ;;
        watchos:arm64) target=aarch64-apple-watchos ;;
        watchsimulator:arm64) target=aarch64-apple-watchos-sim ;;
        watchsimulator:x86_64) target=x86_64-apple-watchos-sim ;;
        *) echo "error: unsupported architecture $PLATFORM_NAME/$arch" >&2; exit 1 ;;
    esac

    (cd "$RUST_DIR" && cargo "+$TOOLCHAIN" rustc -Z build-std=std,panic_abort --locked \
        -p ente-auth-watch-uniffi --lib --crate-type staticlib --target "$target" $release_flag)

    libs="$libs ${CARGO_TARGET_DIR:-$RUST_DIR/target}/$target/$profile/$LIB"
done

mkdir -p "$OUT_DIR"
lipo -create $libs -output "$OUT_DIR/$LIB"
