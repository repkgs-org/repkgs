# imports pre-OS X Macintosh documents (MacWrite, ClarisWorks and many more)
{ package, pkgs }:
package {
  name = "libmwaw";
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
