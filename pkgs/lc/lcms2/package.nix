# Little CMS, colour management
{ package, pkgs }:
package {
  name = "lcms2";
  platforms.posix = true;
  uses = [ "meson" ];
  dependencies = [
    pkgs.libjpeg-turbo
    pkgs.libtiff
  ];
}
