#!/bin/bash
set -euo pipefail

device=${1:?"Usage: login-test.sh SIMULATOR"}
cd "$(dirname "$0")/.."
xcodegen generate
xcrun simctl bootstatus "$device" -b
xcrun simctl uninstall "$device" io.ente.space.demo

cargo run --locked --manifest-path ../../../rust/Cargo.toml \
    -p ente-test-support --bin with-museum -- bash -euc '
    export TEST_RUNNER_ENTE_TEST_API_ORIGIN="$NEXT_PUBLIC_ENTE_ENDPOINT"
    export TEST_RUNNER_ENTE_TEST_EMAIL_SUFFIX="$ENTE_TEST_EMAIL_SUFFIX"
    export TEST_RUNNER_ENTE_TEST_EMAIL_CODE="$ENTE_TEST_EMAIL_CODE"
    exec xcodebuild test -project Space.xcodeproj -scheme Space \
        -destination "platform=iOS Simulator,name=$1" -only-testing:LoginTests \
        ${ENTE_DERIVED_DATA:+-derivedDataPath "$ENTE_DERIVED_DATA"}
' -- "$device"
