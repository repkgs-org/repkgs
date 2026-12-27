# thesaurus library
{ package, pkgs }:
package {
  name = "mythes";
  platforms.posix = true;
  uses = [ "autotools" ];
  dependencies = [ pkgs.hunspell ];
}
