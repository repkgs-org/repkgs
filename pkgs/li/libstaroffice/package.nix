# imports StarOffice documents
{ package, pkgs }:
package {
  name = "libstaroffice";
  platforms.posix = true;
  uses = [ "autotools" ];
  autotools.flags = [
    "--disable-werror"
    "--without-docs"
  ];
  dependencies = [
    pkgs.librevenge
    pkgs.zlib
  ];
}
