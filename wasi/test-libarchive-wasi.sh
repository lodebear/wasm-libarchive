#!/usr/bin/env bash
# Smoke test for the WASI tar, unzip and cpio components under the wasmtime CLI.
#
# Packs and unpacks small trees in a temporary directory and compares the
# files, the messages and the exit status.
#
# Environment:
#   LIBARCHIVE_BUILD_DIR  directory with the components (default: build-wasip2)
#   WASMTIME              wasmtime CLI (default: wasmtime on PATH)
set -euo pipefail
export LC_ALL=C

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="${LIBARCHIVE_BUILD_DIR:-$ROOT/build-wasip2}"
WASMTIME="${WASMTIME:-wasmtime}"

command -v "$WASMTIME" >/dev/null || { echo "Missing $WASMTIME"; exit 1; }
for name in tar unzip cpio; do
  [[ -f "$BUILD_DIR/$name.wasm" ]] || { echo "Missing $BUILD_DIR/$name.wasm; run ./build-libarchive-wasi.sh"; exit 1; }
done
BUILD_DIR="$(cd "$BUILD_DIR" && pwd)"

T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
mkdir "$T/work" "$T/tmp"
cd "$T/work"

failures=0
pass() { echo "PASS $*"; }
fail() { echo "FAIL $*"; failures=$((failures + 1)); }

# The time limit turns a hang into a failed check.
guest() {
  local name="$1"
  shift
  timeout 120 "$WASMTIME" run --dir . --dir "$T/tmp::/tmp" "$BUILD_DIR/$name.wasm" "$@"
}
tar_wasm() { guest tar "$@"; }
unzip_wasm() { guest unzip "$@"; }
cpio_wasm() { guest cpio "$@"; }

# same NAME ACTUAL EXPECTED
same() {
  if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1: got '$2', want '$3'"; fi
}

# check NAME STATUS OUTPUT TOOL ARGUMENT... : run a tool and compare the status
# and standard output. The error output stays in $T/err.
check() {
  local name="$1" want="status $2: $3" tool="$4" status=0 out
  shift 4
  out="$(guest "$tool" "$@" 2>"$T/err")" || status=$?
  same "$name" "status $status: $out" "$want"
}

# same_tree NAME DIRECTORY DIRECTORY: compare names and contents.
same_tree() {
  if diff -r "$2" "$3" >"$T/diff" 2>&1; then pass "$1"; else fail "$1: $(head -3 "$T/diff")"; fi
}

long="$(printf 'long%.0s' {1..40})"
mkdir -p src/sub/deep src/empty other
echo alpha >src/a.txt
echo log >src/x.log
echo umlaut >"src/ü.txt"
echo kanji >"src/日本.txt"
echo space >"src/a b.txt"
echo long >"src/$long"
seq 100000 >src/sub/numbers.txt
head -c 3000000 /dev/urandom >src/sub/deep/random.bin
ln -s a.txt src/link
ln src/a.txt src/hard.txt
echo beta >other/b.txt
touch -t 202401020304.05 src/a.txt src/sub/numbers.txt src/sub other/b.txt

# Every codec, with automatic detection for reading.
for option in -z -j -J --zstd --lzma -Z; do
  mkdir out
  tar_wasm -c "$option" -f a.tar src
  tar_wasm -xf a.tar -C out
  same_tree "tar $option" src out/src
  rm -rf out a.tar
done
mkdir out
tar_wasm -cf - src | tar_wasm -xf - -C out
same_tree "pipe" src out/src
same "symbolic link" "$(readlink out/src/link)" a.txt
if [[ out/src/a.txt -nt src/a.txt || out/src/a.txt -ot src/a.txt || out/src/sub -nt src/sub ]]; then
  fail "time stamps"
else
  pass "time stamps"
fi
tar_wasm -xf - -C out < <(tar_wasm -cf - src) && pass "extract again over existing files"
rm -rf out

# Modes, names, options.
tar_wasm -cf a.tar src other
same "modes" "$(tar_wasm -tvf a.tar src/x.log src/link src/empty other | cut -c1-10 | sort -u | tr '\n' ' ')" "-rw-r--r-- drwxr-xr-x lrwxrwxrwx "
for format in ustar pax gnutar zip; do
  tar_wasm -c --format=$format -f n.tar "src/ü.txt" "src/日本.txt"
  same "names in $format" "$(tar_wasm -tf n.tar | tr '\n' ' ')" "src/ü.txt src/日本.txt "
  mkdir out
  tar_wasm -xf n.tar -C out
  same "extracted names from $format" "$(cat out/src/ü.txt out/src/日本.txt | tr '\n' ' ')" "umlaut kanji "
  rm -rf out
done
tar_wasm -cf c.tar --exclude='*.log' -C src/sub deep -C ../../other b.txt -C ../src a.txt x.log
same "several -C options" "$(tar_wasm -tf c.tar | tr '\n' ' ')" "deep/ deep/random.bin b.txt a.txt "
mkdir out
tar_wasm -xf a.tar -C out --strip-components=2 src/sub
same "strip components" "$(ls out | tr '\n' ' ')" "deep numbers.txt "
rm -rf out
tar_wasm -czf src/self.tgz src 2>"$T/err"
same "archive in its own directory" "$(tar_wasm -tf src/self.tgz | grep -c self; cat "$T/err")" $'0\ntar.wasm: src/self.tgz: Can\'t add archive to itself'
rm src/self.tgz

# All files must be there, also when the reader of the messages is gone.
mkdir out many
for i in {1..300}; do echo "$i" >"many/$i"; done
tar_wasm -cf m.tar many
tar_wasm -xvf m.tar -C out 2>&1 | head -1 >"$T/first"
same_tree "messages into head" many out/many
same "first message" "$(cat "$T/first")" "x many/"
rm -rf out

# Paths that leave the target directory.
mkdir out
tar_wasm -cPf evil.tar -s '|^other|../evil|' other/b.txt
check "path with .." 1 "" tar -xf evil.tar -C out
same "nothing outside" "$(ls -A out; ls -d evil* ../evil* 2>/dev/null)" evil.tar
rm -rf out

# zip archives.
tar_wasm -a -cf a.zip src other
same "unzip -l" "$(unzip_wasm -l a.zip 'other/*' | tail -3 | tr -s ' -')" $' 5 01-02-24 03:04 other/b.txt\n - -\n 5 1 file'
unzip_wasm -q a.zip -d out
same_tree "unzip -d" src out/src
check "unzip -p" 0 beta unzip -p a.zip other/b.txt
unzip_wasm -p a.zip src/sub/deep/random.bin >random.bin
cmp -s random.bin src/sub/deep/random.bin && pass "unzip -p, 3 MB" || fail "unzip -p, 3 MB"
echo changed >out/other/b.txt
status=0
unzip_wasm a.zip other/b.txt -d out </dev/null >"$T/out" 2>&1 || status=$?
same "no answer keeps the file" "$status $(cat out/other/b.txt)" "1 changed"
unzip_wasm -o a.zip other/b.txt -d out
same "unzip -o" "$(cat out/other/b.txt)" beta
check "unzip a missing name" 11 "" unzip -p a.zip missing.txt
same "missing name message" "$(cat "$T/err")" "unzip: filename not matched: missing.txt"
mkdir -p up/lib up/bin
echo js >up/lib/tool.js
ln -s ../lib/tool.js up/bin/tool
tar_wasm -a -cf up.zip up
check "unzip a link with .." 1 "" unzip -q up.zip -d out
same "skipped link message" "$(cat "$T/err")" "unzip: skipping insecure symlink 'up/bin/tool' to '../lib/tool.js'"
tar_wasm -xf up.zip -C out
same_tree "tar -x of a link with .." up out/up
check "unzip a missing archive" 1 "" unzip missing.zip
same "missing archive message" "$(cat "$T/err")" "unzip: Failed to open 'missing.zip'"
check "unzip no zip archive" 1 "" unzip -q src/a.txt
same "no zip archive message" "$(cat "$T/err")" "unzip: Unrecognized archive format"
tar_wasm -a -cf p.zip --passphrase pw --options zip:encryption=zipcrypt other
check "password" 0 beta unzip -P pw -p p.zip other/b.txt
check "no password" 1 "" unzip -p p.zip other/b.txt
rm -rf out

# cpio. The data of a hard link is only at its last name.
mkdir out
printf '%s\n' src/a.txt src/hard.txt other/b.txt | cpio_wasm -o -H newc --quiet >a.cpio
same "cpio -it" "$(cpio_wasm -it --quiet <a.cpio | sort | tr '\n' ' ')" "other/b.txt src/a.txt src/hard.txt "
(cd out && cpio_wasm -idm --quiet <../a.cpio)
same "cpio hard links" "$(cat out/src/a.txt out/src/hard.txt out/other/b.txt | tr '\n' ' ')" "alpha alpha beta "

# Errors: the message starts with the program name.
check "missing file" 1 "" tar -cf e.tar missing.txt
same "missing file message" "$(head -1 "$T/err")" "tar.wasm: missing.txt: Cannot stat: No such file or directory"
head -c 200000 m.tar >cut.tar
check "cut archive" 1 "" tar -xf cut.tar -C out
tar_wasm -czf b.tgz src
head -c 100000 b.tgz >cut.tgz
check "cut gzip archive" 1 "" tar -xf cut.tgz -C out
check "external program" 1 "" tar --use-compress-program=gzip -cf e.tgz other
same "external program message" "$(cat "$T/err")" "tar.wasm: --use-compress-program: cannot start a program in this sandbox, use -z, -j, -J or --zstd"
same "no temporary file" "$(ls -A "$T/tmp")" ""
version="$(tar_wasm --version)"
same "release number" "${version%% - *}" "bsdtar 3.8.12"

if [[ $failures -ne 0 ]]; then
  echo "$failures check(s) failed"
  exit 1
fi
echo "All checks passed"
