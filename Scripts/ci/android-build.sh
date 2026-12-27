#!/bin/bash
set -euo pipefail

# Cross-compiles the tests for Android and stages what a device needs to run them
# in .build/android-tests, where android-test.sh picks them up.
#
# Runs as root inside the swift Docker image, which it installs packages into.
#
# Usage: Scripts/ci/android-build.sh

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$PROJECT_ROOT"

# Must match the image's Swift version exactly: Swift modules don't load across compiler versions.
SWIFT_VERSION="6.4.4"
SWIFT_SDK_CHECKSUM="02cbb6152920de71709c135d21e4b6797ee136825f834ed68396246f4a20f770"
NDK_VERSION="r30"
NDK_SHA1="5107f898313790e449e87eee2183d9a20602dee9"
ARCH="x86_64"

STAGING_DIR=".build/android-tests"
BUILD_ARGS=(--build-tests --enable-all-traits --swift-sdk "$ARCH-unknown-linux-android28")

swift --version

apt-get update
apt-get install -y curl unzip

SWIFT_SDK_BUNDLE="swift-$SWIFT_VERSION-RELEASE_android.artifactbundle.tar.gz"
# Installed from a local file: when SwiftPM downloads the bundle itself, it can abort at exit after a successful install.
curl -fsSL -o "/tmp/$SWIFT_SDK_BUNDLE" "https://download.swift.org/swift-$SWIFT_VERSION-release/android-sdk/swift-$SWIFT_VERSION-RELEASE/$SWIFT_SDK_BUNDLE"
echo "$SWIFT_SDK_CHECKSUM  /tmp/$SWIFT_SDK_BUNDLE" | sha256sum -c -
swift sdk install "/tmp/$SWIFT_SDK_BUNDLE"

curl -fsSL -o /tmp/ndk.zip "https://dl.google.com/android/repository/android-ndk-$NDK_VERSION-linux.zip"
echo "$NDK_SHA1  /tmp/ndk.zip" | sha1sum -c -
unzip -q /tmp/ndk.zip -d /opt
export ANDROID_NDK_HOME="/opt/android-ndk-$NDK_VERSION"

SETUP_SCRIPT=$(find "$HOME" /root -path "*/swift-${SWIFT_VERSION}-RELEASE_android.artifactbundle/swift-android/scripts/setup-android-sdk.sh" -print -quit)
bash "${SETUP_SCRIPT:?setup-android-sdk.sh not found}"
SDK_ROOT="$(dirname "$(dirname "$SETUP_SCRIPT")")"

swift build "${BUILD_ARGS[@]}"
PRODUCTS_DIR="$(swift build "${BUILD_ARGS[@]}" --show-bin-path)"

rm -rf "$STAGING_DIR"
mkdir -p "$STAGING_DIR/runtime"
cp "$PRODUCTS_DIR"/*-test-runner "$PRODUCTS_DIR"/*.so "$STAGING_DIR/"
cp "$SDK_ROOT/swift-resources/usr/lib/swift-$ARCH/android"/*.so \
  "$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/linux-x86_64/sysroot/usr/lib/$ARCH-linux-android/libc++_shared.so" \
  "$STAGING_DIR/runtime/"
