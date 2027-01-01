# shellcheck shell=sh disable=SC2154
# Sourced by the scripts that only have the seed, before luau-host exists
set -eu
export PATH="$seed/bin"
jobs=$NIX_BUILD_CORES
[ "$jobs" != 0 ] || jobs=$(nproc)
top=$PWD

unpack() { # <archive> <folder> <members>...
  from=$1 to=$2
  shift 2
  mkdir "$to"
  bsdtar -xf "$from" -C "$to" --strip-components 1 "$@"
}

compile() { # <compiler> <archive.a> <flags>..., with one source per line on stdin
  cc=$1 archive=$2 obj=$top/obj/$(basename "$2" .a)
  shift 2
  echo "+ $archive"
  mkdir -p "$obj"
  printf '%s\n' "$@" >"$obj/flags"
  # Numbered objects keep files with equal names apart and fix the order of the archive members
  # shellcheck disable=SC2016
  awk '{ printf "%s\n%04d\n", $0, NR }' | cc=$cc obj=$obj xargs -n 2 -P "$jobs" sh -c \
    '$cc "@$obj/flags" -c "$1" -o "$obj/$2.o" || { echo "failed: $1" >&2; exit 255; }' sh
  llvm-ar rcsD "$archive" "$obj"/*.o
}
