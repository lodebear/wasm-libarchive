#!/usr/bin/env bash
# Build tar, unzip and cpio of libarchive as WASI Preview 2 components for the
# Lodebear sandbox. See WASI-BUILD.md for the toolchain, the settings and the
# runtime contract.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
: "${WASI_SDK_PATH:?Set WASI_SDK_PATH to wasi-sdk 35}"
SYSROOT="${WASI_SYSROOT:-$ROOT/../wasi-libc/sysroot-wasip2}"
BUILD_DIR="${LIBARCHIVE_BUILD_DIR:-$ROOT/build-wasip2}"
JOBS="${JOBS:-8}"
# libc functions that wasi/compat.c wraps at link time.
WRAP=(chmod fchmod fstat fstatat linkat lstat stat utimensat write writev)

if [[ ! -d "$SYSROOT" ]]; then
  echo "Sysroot not found at $SYSROOT. Build lodebear/wasi-libc first." >&2
  exit 1
fi
SYSROOT="$(cd "$SYSROOT" && pwd)"
mkdir -p "$BUILD_DIR/wasi"
BUILD_DIR="$(cd "$BUILD_DIR" && pwd)"

# liblzma is the last library that the script builds.
[[ -f "$ROOT/deps/wasi/lib/liblzma.a" ]] ||
  WASI_SYSROOT="$SYSROOT" JOBS="$JOBS" "$ROOT/deps/build-deps-wasi.sh"

# Generate configure from the checkout.
cd "$ROOT"
[[ -f configure ]] || autoreconf -fi

export CC="$WASI_SDK_PATH/bin/clang --target=wasm32-wasip2 --sysroot=$SYSROOT -ffile-prefix-map=$ROOT=/src/libarchive -ffile-prefix-map=$SYSROOT=/sysroot"
export AR="$WASI_SDK_PATH/bin/llvm-ar" RANLIB="$WASI_SDK_PATH/bin/llvm-ranlib"
export CFLAGS="${CFLAGS:--O2}"
export CPPFLAGS="${CPPFLAGS:-} -I$ROOT/wasi/include -I$ROOT/deps/wasi/include -D_WASI_EMULATED_SIGNAL -D_WASI_EMULATED_PROCESS_CLOCKS -D_WASI_EMULATED_GETPID -D_WASI_EMULATED_MMAN"
# The default stack of 64 KiB is small for the compression libraries.
export LDFLAGS="${LDFLAGS:-} -L$BUILD_DIR/wasi -L$ROOT/deps/wasi/lib ${WRAP[*]/#/-Wl,--wrap=} -Wl,-z,stack-size=1048576"
export LIBS="-lwasicompat -lwasi-emulated-signal -lwasi-emulated-process-clocks -lwasi-emulated-getpid -lwasi-emulated-mman"
export PKG_CONFIG_LIBDIR=/nonexistent PKG_CONFIG_PATH=
export CONFIG_SITE="$ROOT/wasi/config.site"

# A configured directory keeps its compiler and sysroot. Do not mix two.
if [[ -f "$BUILD_DIR/Makefile" ]] && ! grep -Fqx "CC = $CC" "$BUILD_DIR/Makefile"; then
  echo "The compiler or the sysroot changed. Use a fresh LIBARCHIVE_BUILD_DIR." >&2
  exit 1
fi

# Build the compat layer first: the configure link tests use it.
cd "$BUILD_DIR"
$CC $CFLAGS $CPPFLAGS -Wall -Wextra -c "$ROOT/wasi/compat.c" -o wasi/compat.o
rm -f wasi/libwasicompat.a
"$AR" rcs wasi/libwasicompat.a wasi/compat.o

if [[ ! -f Makefile ]]; then
  "$ROOT/configure" --host=wasm32-wasip2 --build="$("$ROOT/build/autoconf/config.guess")" \
    --disable-shared --disable-bsdcat --disable-acl --disable-xattr \
    --without-openssl --without-lz4 --without-libb2 --without-xml2 --without-expat
fi

# The Makefile does not know libwasicompat.a: always link again.
rm -f bsdtar bsdunzip bsdcpio
make -j"$JOBS" bsdtar bsdunzip bsdcpio
# The names of the commands. The directory has folders called tar and unzip.
cp bsdtar tar.wasm
cp bsdunzip unzip.wasm
cp bsdcpio cpio.wasm
echo "Built $BUILD_DIR/tar.wasm, unzip.wasm and cpio.wasm"
