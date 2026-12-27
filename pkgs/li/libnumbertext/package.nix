# numbers to number names in many languages
{ package }:
package {
  name = "libnumbertext";
  platforms.posix = true;
  uses = [ "autotools" ];
  patches = [ ./relocatable.patch ];
}
