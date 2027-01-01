# imports Microsoft Works and Quattro Pro documents
{ package, pkgs }:
package {
  name = "libwps";
  platforms.posix = true;
  uses = [ "autotools" ];
  autotools.flags = [
    "--disable-werror"
    "--without-docs"
  ];
  dependencies = [
    pkgs.librevenge
  ];
}
