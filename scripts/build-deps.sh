#!/bin/bash
# Builds the two native dependencies into vendor/:
#   vendor/openssl  - static OpenSSL (arm64, macOS 13+)
#   vendor/tdlib    - libtdjson.dylib (Telegram's TDLib, OpenSSL linked in statically)
# Needs: Command Line Tools, cmake, gperf. Takes a long time the first time (TDLib is big).
# JOBS controls parallel compile jobs (default 1, gentle on 8 GB Macs).
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$(pwd)

OPENSSL_VERSION=3.6.4
OPENSSL_SHA256=9bffaa1ad1e07b354c21bd3324ec02fa15579f45a7d0494b3e74bc449b7333ef
TDLIB_COMMIT=ba53e6aefe05047ca11c476bfad519c5d580e7d5
MIN_MACOS=13.0
JOBS=${JOBS:-1}

SRC="$ROOT/vendor/src"
mkdir -p "$SRC"
export MACOSX_DEPLOYMENT_TARGET=$MIN_MACOS

# ---------- OpenSSL ----------
if [ ! -f "$ROOT/vendor/openssl/lib/libcrypto.a" ]; then
  echo "==> OpenSSL $OPENSSL_VERSION"
  cd "$SRC"
  TARBALL=openssl-$OPENSSL_VERSION.tar.gz
  [ -f "$TARBALL" ] || curl -fL -o "$TARBALL" "https://github.com/openssl/openssl/releases/download/openssl-$OPENSSL_VERSION/$TARBALL"
  echo "$OPENSSL_SHA256  $TARBALL" | shasum -a 256 -c -
  rm -rf "openssl-$OPENSSL_VERSION" && tar xzf "$TARBALL"
  cd "openssl-$OPENSSL_VERSION"
  ./Configure darwin64-arm64-cc no-shared no-tests no-docs "-mmacosx-version-min=$MIN_MACOS" --prefix="$ROOT/vendor/openssl" --libdir=lib
  make -j"$JOBS" build_libs
  make install_dev
fi

# ---------- TDLib ----------
if [ ! -f "$ROOT/vendor/tdlib/lib/libtdjson.dylib" ]; then
  echo "==> TDLib $TDLIB_COMMIT"
  cd "$SRC"
  if [ ! -d td ]; then
    git clone https://github.com/tdlib/td.git td
  fi
  cd td && git fetch -q origin && git checkout -q "$TDLIB_COMMIT"
  mkdir -p build && cd build
  cmake -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_OSX_DEPLOYMENT_TARGET=$MIN_MACOS \
        -DCMAKE_OSX_ARCHITECTURES=arm64 \
        -DOPENSSL_ROOT_DIR="$ROOT/vendor/openssl" \
        -DOPENSSL_USE_STATIC_LIBS=TRUE \
        -DCMAKE_INSTALL_PREFIX:PATH="$ROOT/vendor/tdlib" \
        ..
  cmake --build . --target tdjson -j "$JOBS"
  mkdir -p "$ROOT/vendor/tdlib/lib" "$ROOT/vendor/tdlib/include/td/telegram"
  cp -L libtdjson.dylib "$ROOT/vendor/tdlib/lib/libtdjson.dylib"
  cp ../td/telegram/td_json_client.h "$ROOT/vendor/tdlib/include/td/telegram/"
  cp td/telegram/tdjson_export.h "$ROOT/vendor/tdlib/include/td/telegram/"
  install_name_tool -id @rpath/libtdjson.dylib "$ROOT/vendor/tdlib/lib/libtdjson.dylib"
fi

echo "==> Linked libraries of libtdjson.dylib (should be system only):"
otool -L "$ROOT/vendor/tdlib/lib/libtdjson.dylib"
echo "DEPS OK"
