#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
out=$(mktemp -d)
echo "Artifacts: $out"
export NIOMA_PROBE_LIB="$out/probe.dylib" TS_NO_LOGS_NO_SUPPORT=true
go build -buildmode=c-shared -o "$NIOMA_PROBE_LIB" .
go test -v -count=1 -timeout 60s .
if [[ ${1:-} == --mobile ]]; then
  ndk=${ANDROID_NDK_HOME:-"$HOME/Library/Android/sdk/ndk/27.0.12077973"}
  export CGO_ENABLED=1 GOARCH=arm64
  CC="$ndk/toolchains/llvm/prebuilt/darwin-x86_64/bin/aarch64-linux-android23-clang" GOOS=android go build -ldflags="-s -w" -buildmode=c-shared -o "$out/libnioma_probe.so" .
  flags="-isysroot $(xcrun --sdk iphoneos --show-sdk-path) -arch arm64 -miphoneos-version-min=15.0"
  CC="$(xcrun --sdk iphoneos -f clang)" CGO_CFLAGS="$flags" CGO_LDFLAGS="$flags" GOOS=ios go build -buildmode=c-archive -o "$out/probe_ios.a" .
fi
