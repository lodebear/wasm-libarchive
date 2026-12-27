#!/usr/bin/env bash
# Build the compression libraries that libarchive needs and the shared sysroot
# does not have, as static WASI Preview 2 libraries from pinned release tags.
# The sources go to deps/src and the results to deps/wasi; Git ignores both.
# build-libarchive-wasi.sh runs this script when deps/wasi is not complete.
set -euo pipefail

DEPS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
: "${WASI_SDK_PATH:?Set WASI_SDK_PATH to wasi-sdk 35}"
SYSROOT="${WASI_SYSROOT:-$DEPS/../../wasi-libc/sysroot-wasip2}"
SRC="$DEPS/src"
PREFIX="$DEPS/wasi"
JOBS="${JOBS:-8}"
ZLIB_TAG=v1.4
BZIP2_TAG=bzip2-1.0.8
XZ_TAG=v5.8.5
ZSTD_TAG=v1.6.0

if [[ ! -d "$SYSROOT" ]]; then
  echo "Sysroot not found at $SYSROOT. Build lodebear/wasi-libc first." >&2
  exit 1
fi
SYSROOT="$(cd "$SYSROOT" && pwd)"
mkdir -p "$SRC" "$PREFIX/lib" "$PREFIX/include"

CC=("$WASI_SDK_PATH/bin/clang" --target=wasm32-wasip2 "--sysroot=$SYSROOT"
  "-ffile-prefix-map=$DEPS=/src/libarchive/deps" "-ffile-prefix-map=$SYSROOT=/sysroot")
read -ra OPT <<<"${CFLAGS:--O2}"

# fetch NAME TAG URL: check out the release tag to deps/src/NAME.
fetch() {
  [[ -d "$SRC/$1" ]] || git -c advice.detachedHead=false clone --depth 1 --branch "$2" "$3" "$SRC/$1"
}

# archive LIBRARY DIRECTORY FLAG... -- FILE...: compile the files into a library.
archive() {
  local library="$1" objects="$2" flags=() file
  shift 2
  while [[ "$1" != -- ]]; do flags+=("$1"); shift; done
  shift
  mkdir -p "$objects"
  for file in "$@"; do
    while (($(jobs -rp | wc -l) >= JOBS)); do wait -n; done
    "${CC[@]}" "${OPT[@]}" "${flags[@]}" -c "$file" -o "$objects/$(basename "$file" .c).o" &
  done
  while (($(jobs -rp | wc -l) > 0)); do wait -n; done
  rm -f "$PREFIX/lib/$library"
  "$WASI_SDK_PATH/bin/llvm-ar" rcs "$PREFIX/lib/$library" "$objects"/*.o
  echo "Built $PREFIX/lib/$library"
}

# zlib: gzip archives and the deflate method of zip.
fetch zlib "$ZLIB_TAG" https://github.com/madler/zlib.git
cd "$SRC/zlib"
archive libz.a "$SRC/zlib-objects" -DHAVE_UNISTD_H -DHAVE_STDARG_H -- \
  adler32.c compress.c crc32.c deflate.c infback.c inffast.c inflate.c \
  inftrees.c trees.c uncompr.c zutil.c
cp zlib.h zconf.h "$PREFIX/include/"

# bzip2.
fetch bzip2 "$BZIP2_TAG" https://sourceware.org/git/bzip2.git
cd "$SRC/bzip2"
archive libbz2.a "$SRC/bzip2-objects" -- \
  blocksort.c huffman.c crctable.c randtable.c compress.c decompress.c bzlib.c
cp bzlib.h "$PREFIX/include/"

# zstd, without threads, which are off unless ZSTD_MULTITHREAD is defined.
fetch zstd "$ZSTD_TAG" https://github.com/facebook/zstd.git
cd "$SRC/zstd/lib"
archive libzstd.a "$SRC/zstd-objects" -DXXH_NAMESPACE=ZSTD_ -DZSTD_LEGACY_SUPPORT=0 -- \
  common/*.c compress/*.c decompress/*.c
cp zstd.h zstd_errors.h "$PREFIX/include/"

# liblzma for xz and lzma, without threads. CMake writes its config.h.
fetch xz "$XZ_TAG" https://github.com/tukaani-project/xz.git
cmake -S "$SRC/xz" -B "$SRC/xz-objects" --fresh \
  -DCMAKE_TOOLCHAIN_FILE="$WASI_SDK_PATH/share/cmake/wasi-sdk-p2.cmake" \
  -DCMAKE_SYSROOT="$SYSROOT" -DCMAKE_BUILD_TYPE=None -DCMAKE_C_FLAGS="${CC[*]:3} ${OPT[*]}" \
  -DCMAKE_INSTALL_PREFIX="$PREFIX" -DBUILD_SHARED_LIBS=OFF -DXZ_THREADS=no -DXZ_NLS=OFF \
  -DXZ_DOC=OFF -DXZ_TOOL_XZ=OFF -DXZ_TOOL_XZDEC=OFF -DXZ_TOOL_LZMADEC=OFF \
  -DXZ_TOOL_LZMAINFO=OFF -DXZ_TOOL_SCRIPTS=OFF
cmake --build "$SRC/xz-objects" -j "$JOBS" --target liblzma
cp "$SRC/xz-objects/liblzma.a" "$PREFIX/lib/"
cp -R "$SRC/xz/src/liblzma/api/lzma.h" "$SRC/xz/src/liblzma/api/lzma" "$PREFIX/include/"
echo "Built $PREFIX/lib/liblzma.a"
