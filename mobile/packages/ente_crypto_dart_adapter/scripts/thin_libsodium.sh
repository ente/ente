#!/bin/sh
set -eu

if [ "$PLATFORM_NAME" != iphoneos ] || [ "$CONFIGURATION" != Release ]; then
    exit 0
fi

binary="$1"
archs=$(lipo -archs "$binary")
case " $archs " in
    *" arm64e "*) lipo -remove arm64e -output "$binary" "$binary" ;;
esac
