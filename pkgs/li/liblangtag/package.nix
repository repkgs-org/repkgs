# IETF BCP 47 language tags, with the IANA subtag registry
{ package, pkgs }:
package {
  name = "liblangtag";
  platforms.posix = true;
  uses = [ "autotools" ];
  patches = [ ./relocatable.patch ];
  autotools.flags = [
    "--disable-introspection"
    "--disable-modules"
  ];
  dependencies = [ pkgs.libxml2 ];
}
