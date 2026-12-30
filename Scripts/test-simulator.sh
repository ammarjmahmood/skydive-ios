#!/bin/bash
# Execute directly to test on a booted iOS Simulator. The individual test
# scripts source these helpers and default to the host Swift toolchain.
compile_swift_fixture() {
    if [[ -n "${SKYDIVE_TEST_SIMULATOR:-}" ]]; then
        xcrun --sdk iphonesimulator swiftc -sdk "$SKYDIVE_TEST_SDK" \
            -target "$SKYDIVE_TEST_TARGET" "$@"
    else
        swiftc "$@"
    fi
}

run_swift_fixture() {
    if [[ -n "${SKYDIVE_TEST_SIMULATOR:-}" ]]; then
        xcrun simctl spawn "$SKYDIVE_TEST_SIMULATOR" "$@"
    else
        "$@"
    fi
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    set -eu
    cd "$(dirname "$0")/.."
    export SKYDIVE_TEST_SIMULATOR="${1:-booted}"
    version=$(xcrun simctl getenv "$SKYDIVE_TEST_SIMULATOR" SIMULATOR_RUNTIME_VERSION)
    sdk=$(xcrun --sdk iphonesimulator --show-sdk-path)
    export SKYDIVE_TEST_SDK="$sdk"
    export SKYDIVE_TEST_TARGET="$(uname -m)-apple-ios$version-simulator"
    echo "Testing discovery and reconnect on $SKYDIVE_TEST_TARGET ($SKYDIVE_TEST_SIMULATOR)"
    bash Scripts/test-cellular-discovery.sh
    bash Scripts/test-reconnect.sh
fi
