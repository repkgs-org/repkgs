# imports CorelDRAW drawings
{ package, pkgs }:
package {
  name = "libcdr";
  platforms.posix = true;
  uses = [ "autotools" ];
  autotools.flags = [
    "--disable-werror"
    "--without-docs"
    "--disable-tests"
  ];
  dependencies = [
    pkgs.librevenge
    pkgs.icu
    pkgs.lcms2
    pkgs.zlib
    pkgs.boost
  ];
}
