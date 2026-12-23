#!/bin/bash
set -eu
cd "$(dirname "$0")"
export CGO_ENABLED=1 GOARCH=arm64
if [[ ${1:-} != ios ]]; then
 ndk=${ANDROID_NDK_HOME:-"$HOME/Library/Android/sdk/ndk/27.0.12077973"}
 out=../../mobile/android/app/src/main/jniLibs/arm64-v8a
 mkdir -p "$out"
 CC="$ndk/toolchains/llvm/prebuilt/darwin-x86_64/bin/aarch64-linux-android23-clang" GOOS=android go build -tags ts_omit_logtail -ldflags="-s -w" -buildmode=c-shared -o "$out/libniomanet.so" .
fi
if [[ ${1:-} != android ]]; then
 flags="-isysroot $(xcrun --sdk iphoneos --show-sdk-path) -arch arm64 -miphoneos-version-min=15.0"
 CC="$(xcrun --sdk iphoneos -f clang)" CGO_CFLAGS="$flags" CGO_LDFLAGS="$flags" GOOS=ios go build -tags ts_omit_logtail -buildmode=c-archive -o ../../mobile/ios/Flutter/libniomanet.a .
fi
