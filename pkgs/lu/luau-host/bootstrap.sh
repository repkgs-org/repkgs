#!/bin/sh
# Builds luau-host from only the seed and the static libraries of bootstrap/static.sh, because the first
# toolchain already needs it. bootstrap/default.nix sets the lower-case variables
# shellcheck disable=SC2154
# shellcheck source=bootstrap/compile.sh
. "$compile"

unpack "$luau" luau '*/VM' '*/Compiler' '*/Common' '*/Ast' '*/Bytecode'
cd luau
includes=$(for d in VM VM/src Compiler Common Ast Bytecode; do
  case $d in */src) echo "-I$d" ;; *) echo "-I$d/include" ;; esac
done)
# shellcheck disable=SC2086
printf '%s\n' VM/src/*.cpp Compiler/src/*.cpp Common/src/*.cpp Ast/src/*.cpp Bytecode/src/*.cpp |
  compile "$static/bin/c++" "$top/luau.a" -std=c++17 -O2 -DNDEBUG $includes
mkdir -p "$out/bin"
# shellcheck disable=SC2086
"$static/bin/c++" -std=c++17 -O2 -Wall -Wextra -Werror $includes "$host"/*.cpp "$top/luau.a" -s -o "$out/bin/luau-host"

# host_test.luau needs an empty directory
mkdir "$top/test"
cd "$top/test"
"$out/bin/luau-host" "$modules/host_test.luau" "$out/bin/luau-host"
