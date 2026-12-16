#!/usr/bin/env bash
# Rebuilds the bundled helpers into bin/. Nothing here needs root.
#   Linux helper  : Rust, static musl (rustup target add x86_64-unknown-linux-musl)
#   Windows helper: C, cross-compiled with Zig (ZIG=/path/to/zig; a zig tarball in your home folder works)
set -euo pipefail
cd "$(dirname "$0")/.."
python3 tools/make_icons.py
( cd helpers/linux-helper && RUSTFLAGS="--remap-path-prefix=$HOME=/build --remap-path-prefix=$PWD=/src" cargo build --release --target x86_64-unknown-linux-musl )
mkdir -p bin/linux bin/windows
cp helpers/linux-helper/target/x86_64-unknown-linux-musl/release/aiss-helper bin/linux/
"${ZIG:-zig}" cc -target x86_64-windows-gnu -O2 -s -Wl,--subsystem,windows -o bin/windows/aiss-idle.exe helpers/windows-idle/idle_win.c
rm -f bin/windows/*.pdb
ls -la bin/*/
