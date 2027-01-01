# imports QuarkXPress documents
{ package, pkgs }:
package {
  name = "libqxp";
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
    pkgs.boost
  ];
}
