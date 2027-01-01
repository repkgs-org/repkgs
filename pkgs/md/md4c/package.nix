# Markdown parser in C, and its HTML renderer
{ package }:
package {
  name = "md4c";
  platforms.posix = true;
  uses = [ "cmake" ];
  bin = [ "md2html" ];
}
