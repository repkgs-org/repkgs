# the nongnu libunwind (unw_* over ptrace and core dumps), not LLVM's unwinder
{ package, pkgs }:
package {
  name = "libunwind";
  uses = [ "autotools" ];
  patches = [ ./upstream-test-runner-relative.patch ];
  phases.before."autotools.configure" = {
    name = "fix-configure";
    run = ''
      # 1.8.4 comes from the libtool of Debian: it does not link the libraries of a library, and
      # then the test programs do not find liblzma.so.5. -fno-ipa-sra is an option of GCC only,
      # 1.10.0 has the check for it
      sed -E -i -e 's/(link_all_deplibs(_CXX)?)=no/\1=unknown/g' -e 's/ -fno-ipa-sra//' $src/configure
    '';
  };
  dependencies = [
    pkgs.xz
    pkgs.zlib
  ];
  platforms.os = [ "linux" ];
}
