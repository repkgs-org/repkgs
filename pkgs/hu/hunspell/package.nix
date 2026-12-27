# spell checker and morphological analyser library
{ package }:
package {
  name = "hunspell";
  platforms.posix = true;
  uses = [ "autotools" ];
  patches = [ ./relocatable.patch ];
  autotools.flags = [
    "--disable-nls"
    "--without-ui"
    "--without-readline"
  ];
}
