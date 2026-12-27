# WASI build

This branch builds the `tar`, `unzip` and `cpio` programs of libarchive 3.8.12
as three WebAssembly components for WASI Preview 2 (`wasm32-wasip2`), for the
Lodebear sandbox. It is upstream libarchive plus a small support layer in
`wasi/` and a few changes in the sources, each inside `#ifdef __wasi__`.

A WASI guest cannot start another program, and GNU tar starts `gzip` or `xz`
for every compressed archive. These programs have the codecs built in.

## Toolchain

Set `WASI_SDK_PATH` to wasi-sdk 35. Check out `lodebear/wasi-libc` alongside
this repository and build its Preview 2 sysroot:

```sh
../wasi-libc/build-wasi-libc.sh
```

The sysroot defaults to `../wasi-libc/sysroot-wasip2`. Export an absolute
`WASI_SYSROOT` for every step to use a different one.

A git checkout has no `configure` script. The first build runs
`autoreconf -fi`, which needs autoconf, automake and libtool. Delete
`configure` to run this step again.

The first build also runs `deps/build-deps-wasi.sh`, which downloads zlib,
bzip2, zstd and xz from pinned release tags and builds their libraries into
`deps/wasi`, without threads. It needs CMake for xz. Delete that directory after
changing the toolchain.

## Build

```sh
WASI_SDK_PATH=/path/to/wasi-sdk ./build-libarchive-wasi.sh
```

The results are `build-wasip2/tar.wasm`, `unzip.wasm` and `cpio.wasm`. They are
upstream's `bsdtar`, `bsdunzip` and `bsdcpio`. Other settings:

| Variable | Default | Meaning |
| --- | --- | --- |
| `WASI_SYSROOT` | `../wasi-libc/sysroot-wasip2` | Preview 2 sysroot |
| `LIBARCHIVE_BUILD_DIR` | `build-wasip2` | Out-of-tree build directory |
| `JOBS` | `8` | Parallel make jobs |
| `CFLAGS` | `-O2` | Compiler flags |

The build uses autotools and not CMake, as the other ports do. `configure` runs
no test programs in a cross build, and its guesses are right for this sysroot.
The configure step runs once per build directory. Delete the directory after
changing the toolchain, the compiler flags, the configure options or the list
of wrapped functions.

## What is changed

- `wasi/include/`: headers that include the wasi-libc header of the same name
  and declare what it leaves out. `wasi_compat.h` declares the functions that the
  changed sources call.
- `wasi/compat.c`: those functions, plus wrappers for libc functions. The build
  script lists the wrapped functions in `WRAP` and gives them to the linker with
  `--wrap`:
  - `stat()` and its relatives report 0644 for files and 0755 for directories.
    WASI has no permission bits, and an archive would store mode 0;
  - `chmod()`, `fchmod()` and the time of a symbolic link do not fail;
  - `linkat()` makes a copy when the host refuses a hard link;
  - `write()` takes the whole buffer, which `unzip` expects.
- `wasi/config.site`: turns off `statvfs()`, which always fails.
- `libarchive/archive_read_disk_posix.c`: `tar` keeps the parent of each open
  directory open. WASI refuses to open `..` of a directory.
- `libarchive/archive_write_disk_posix.c`: owners are ignored. The data of a hard
  link in a `cpio` archive goes to all copies of the file.
- `libarchive/archive_util.c`: a temporary file is deleted at the end and not
  while it is open, because the sandbox cannot read a file without a name.
- `tar/write.c`, `cpio/cpio.c`: an archive in the directory that is packed is
  recognized by its path. Upstream compares `st_ino`, which is a hash in WASI and
  changes while the file grows.
- `tar/bsdtar.c`, `unzip/bsdunzip.c`, `cpio/cpio.c`: messages wait in memory until
  all files are written. The sandbox stops a program as soon as the reader of its
  output is gone, as in `tar xvf a.tar 2>&1 | head -5`, and the other files would
  be missing.
- `unzip/bsdunzip.c`: a name that is not in the archive gives a message and
  status 11, and a skipped entry gives status 1, as in Info-ZIP's `unzip`.
  Upstream returns 0. `-l`, `-t` and `-Z1` show only the named files.
- `tar/bsdtar.c`, `libarchive_fe/passphrase.c` and
  `libarchive/archive_read_support_filter_program.c`: a clear error where the
  program would start a child process or ask for a passphrase.

## Runtime contract

The components import only standard WASI 0.2 interfaces: `wasi:cli`, `wasi:io`,
`wasi:clocks`, `wasi:filesystem` and `wasi:random`. They need:

- read access to the packed files and write access to the target directory;
- a temporary directory to write 7-Zip and ISO 9660 archives: `TMPDIR`, or `/tmp`
  when it is not set;
- a host that supports `wasi:cli/exit.exit-with-code` for the status 11.

File names are UTF-8, also without a `LANG` variable. `tar` reads and writes gzip,
bzip2, xz, lzma, zstd and compress, and also zip, 7-Zip, cpio and ISO 9660
archives. It reads more formats, for example RAR and CAB.

There is no terminal. `unzip` reads the answer for an existing file from standard
input. At the end of the input it keeps that file and all other existing files and
ends with status 1. Use `-o` to replace them.

Not available in these builds:

- external programs: `--use-compress-program`, and archives with lz4, lzop, lrzip
  or grzip compression;
- file permissions and owners: a script loses its executable bit on the host, and
  new archives store 0644 or 0755 and the owner 0. `--mode`, `--uid` and `--gid`
  set other values;
- hard links in the sandbox: each name gets its own copy;
- AES encryption in zip archives, and digests in mtree files, because no crypto
  library is linked. Traditional zip encryption works with `--passphrase` and
  `-P`. There is no passphrase prompt;
- access control lists, extended attributes and file flags;
- file names that are not valid UTF-8, because WASI passes paths as Unicode
  strings. For an old zip archive, name the encoding with `unzip -O cp437`;
- the check for the archive itself when it goes to standard output: `tar cf - . >
  out.tar` adds an incomplete `out.tar`. Use `-f`;
- cleanup after a stop from outside: when the host ends the program, for example
  at a time limit, there are no messages.

The sandbox adds limits of its own, which are the same for each program. It does
not create a symbolic link with an absolute target or a target outside the
workspace: `tar` reports each such link, extracts the other files and ends with
status 1. It does not open a file that has more than one hard link.

The programs behave like the BSD ones and not like GNU tar and Info-ZIP:

- `tar` options come before the file names: `tar czf a.tgz --exclude='*.log' dir`;
- patterns always work for `tar x` and `tar t`, and `--wildcards` does not exist.
  Use `-s /old/new/` for `--transform`. `-I` reads a list of names;
- `tar -v` writes the names to standard error;
- `unzip -v` does not know the method, the compressed size and the checksum.
  `-Z` supports `-Z1` only, and `-o` prints no names;
- `unzip` does not restore the time of a directory. It skips a symbolic link with
  `..` in its target, with a message and status 1. `tar xf a.zip` creates it and
  restores the time.

## Test

`wasi/test-libarchive-wasi.sh` runs the components under the wasmtime CLI in a
temporary directory. It checks every codec, pipes, modes, time stamps, names
outside ASCII, `-C`, archives in their own directory, paths with `..`, zip and
cpio archives, messages and exit statuses.

```sh
WASMTIME=/path/to/wasmtime ./wasi/test-libarchive-wasi.sh
```

The wasmtime CLI makes real hard links, has stable inode numbers and does not stop
a program when the reader of a pipe closes. Check archives with hard links, `tar
czf out.tgz .` and `tar xvf a.tar 2>&1 | head -1` in the sandbox as well.
