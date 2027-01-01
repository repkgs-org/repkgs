# imports WordPerfect Graphics
{ package, pkgs }:
package {
  name = "libwpg";
  platforms.posix = true;
  uses = [ "autotools" ];
  autotools.flags = [
    "--disable-werror"
    "--without-docs"
  ];
  dependencies = [
    pkgs.librevenge
    pkgs.boost
    pkgs.libwpd
  ];
}
