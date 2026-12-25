{ package }:
package {
  name = "xxhash";
  uses = [ "cmake" ];
  cmake.root = "build/cmake"; # the Makefile only knows ELF and Mach-O
}
