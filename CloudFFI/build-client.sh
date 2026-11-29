#!/bin/sh
# Builds koda-cloud's client library for one platform and puts it in CloudFFI/lib/<platform>/,
# where the app's build finds it (CloudFFI/README.md). Usage:
#   CloudFFI/build-client.sh <path to koda-cloud> ios|mac
set -eu
cloud="$1"; platform="$2"
here="$(cd "$(dirname "$0")" && pwd)"
out="$here/lib/$platform"
mkdir -p "$out"
cd "$cloud/client"
case "$platform" in
  ios)
    export IPHONEOS_DEPLOYMENT_TARGET=26.0
    cargo build --release --target aarch64-apple-ios
    cp target/aarch64-apple-ios/release/libkoda_client.a "$out/"
    ;;
  mac)
    export MACOSX_DEPLOYMENT_TARGET=26.0
    cargo build --release --target aarch64-apple-darwin
    cargo build --release --target x86_64-apple-darwin
    lipo -create target/aarch64-apple-darwin/release/libkoda_client.a \
      target/x86_64-apple-darwin/release/libkoda_client.a -output "$out/libkoda_client.a"
    ;;
  *) echo "platform is ios or mac" >&2; exit 2 ;;
esac
ls -l "$out/libkoda_client.a"
