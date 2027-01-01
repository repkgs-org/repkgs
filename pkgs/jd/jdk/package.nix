# OpenJDK from source, headless (no X11 in the set yet), booted by jdk-bootstrap.
{
  package,
  pkgs,
  buildPkgs,
  platform,
  on,
}:
package {
  name = "jdk";
  # HotSpot's LoongArch port is Loongson's fork, not in mainline
  platforms.cpu = [
    "x86_64"
    "aarch64"
    "riscv64"
    "powerpc64le"
  ];
  dependencies = [
    pkgs.zlib
    pkgs.libpng
    pkgs.freetype
    pkgs.alsa-lib
    pkgs.libffi
    pkgs.cups-headers # headers only, for the target
    pkgs.fontconfig-headers
  ];
  buildDependencies = [
    buildPkgs.jdk-bootstrap
    buildPkgs.autoconf # the repo ships no generated configure
    buildPkgs.bash
    buildPkgs.zip
    buildPkgs.unzip
  ]
  ++ on platform.cross [ buildPkgs.jdk ];
  patches = [ ./upstream-riscv-float-type.patch ];
  phases = [
    "jdk.configure"
    "jdk.build"
    "jdk.install"
  ];
  bin = [
    "java"
    "javac"
    "jar"
  ];
  exports = false;
}
