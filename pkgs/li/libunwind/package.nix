# the nongnu libunwind (unw_* over ptrace and core dumps), not LLVM's unwinder
{ package, pkgs }:
package {
  name = "libunwind";
  uses = [ "autotools" ];
  patches = [
    ./upstream-clang-shadow-stack.patch
    ./upstream-test-runner-relative.patch
  ];
  # upstream links its libraries with -nostartfiles, and jig gives such a link no RUNPATH. Then a
  # program that uses libunwind does not find liblzma.so.5
  autotools.makeFlags = [ "LDFLAGS_NOSTARTFILES=" ];
  dependencies = [
    pkgs.xz
    pkgs.zlib
  ];
  platforms.os = [ "linux" ];
}
