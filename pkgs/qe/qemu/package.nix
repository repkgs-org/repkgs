# qemu user-mode emulators only (cross tests: platform.emulator). System emulation, tools, docs off.
{
  package,
  pkgs,
  buildPkgs,
}:
package {
  name = "qemu";
  # riscv64 is missing because clang 23.1.1 segfaults on target/arm/helper.c there (LLVM bug)
  platforms.cpu = [
    "x86_64"
    "aarch64"
    "loongarch64"
    "powerpc64le"
  ];
  dependencies = [
    pkgs.glib
    pkgs.zlib
  ];
  buildDependencies = [
    buildPkgs.cpython
    buildPkgs.ninja
  ];
  phases = [
    "qemu.configure"
    "qemu.build"
    "qemu.install"
  ];
  tests.run = false;
  bin = [
    "qemu-aarch64"
    "qemu-loongarch64"
    "qemu-ppc64le"
    "qemu-riscv64"
    "qemu-x86_64"
  ];
}
