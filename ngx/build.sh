#!/bin/zsh
# Builds the NvAPI / NGX probe DLLs (x86-64 PE) into ngx/out/.
set -euo pipefail
cd "${0:A:h}"
CC=../vendor/toolchains/llvm-mingw-20260922-ucrt-macos-universal/bin/x86_64-w64-mingw32-clang
mkdir -p out
RC=${CC%clang}windres
$RC nvngx.rc -O coff -o out/nvngx.res
$CC -std=c11 -O2 -Wall -Wextra -Werror -Wno-unused-parameter -shared -static -o out/nvapi64.dll nvapi64.c
$CC -std=c11 -O2 -Wall -Wextra -Werror -Wno-unused-parameter -shared -static -o out/nvngx.dll nvngx.c out/nvngx.res
ls -la out
