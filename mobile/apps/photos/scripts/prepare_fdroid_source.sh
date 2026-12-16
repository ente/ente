#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."

fail() {
    echo "prepare_fdroid_source: $*" >&2
    exit 1
}

assert_rust_pin_is_latest_stable() {
    local rust_1_1_release=1435190400
    local rust_release_interval=$((42 * 24 * 60 * 60))
    local pin minor next_release source_time
    pin=$(sed -n "s/^  String get _toolchain => '\(1\.[0-9.]*\)';$/\1/p" ../../cargokit/build_tool/lib/src/builder.dart)
    [[ -n "$pin" ]] || return 0
    minor=${pin#1.}
    minor=${minor%%.*}
    next_release=$((rust_1_1_release + minor * rust_release_interval))
    source_time=${SOURCE_DATE_EPOCH:-$(git log -1 --format=%ct)}
    ((source_time < next_release)) ||
        fail "Rust $pin was not the latest stable when this source was committed. Bump the Rust version in the F-Droid recipe."
}

remove_direct_dependencies() {
    local count
    count=$(rg -c "^  (firebase_core|firebase_messaging|in_app_purchase|in_app_purchase_storekit):" pubspec.yaml || true)
    [[ "$count" == "4" ]] || fail "expected four restricted dependencies in pubspec.yaml"
    perl -0pi -e 's/^  (firebase_core|firebase_messaging|in_app_purchase|in_app_purchase_storekit):[^\n]*\n//mg' pubspec.yaml
}

remove_playstore_sources() {
    ../../packages/install_source/scripts/prepare_fdroid_source.sh
    sed -i.bak '/com.google.gms.google-services/d' android/app/build.gradle
    rm android/app/build.gradle.bak
    rm -f android/app/google-services.json
}

copy_fdroid_overlay() {
    cp -R fdroid/overlay/lib/. lib/
}

assert_fdroid_source() {
    if rg -n "package:(firebase_core|firebase_messaging|in_app_purchase)" lib pubspec.yaml; then
        fail "restricted package imports or direct dependencies remain"
    fi

    if rg -n "FirebaseMessaging|Firebase\\.initializeApp|RemoteMessage|InAppPurchase|PurchaseStatus" lib; then
        fail "restricted Firebase or in-app purchase references remain"
    fi

    if rg -n "com\\.android\\.installreferrer|InstallReferrer(Client|StateListener)|installreferrer" android/app/build.gradle android/app/src ../../packages/install_source/android; then
        fail "Play install referrer dependency or source remains"
    fi
}

assert_rust_pin_is_latest_stable
remove_direct_dependencies
remove_playstore_sources
copy_fdroid_overlay
assert_fdroid_source
