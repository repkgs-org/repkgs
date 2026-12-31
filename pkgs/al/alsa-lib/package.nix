{ package }:
package {
  name = "alsa-lib";
  platforms.os = [ "linux" ];
  uses = [ "autotools" ];
  patches = [
    ./relocatable.patch
    # upstream repairs in master, no release has them: remove with 1.2.17
    ./CVE-2026-90781.patch
    ./CVE-2026-96675.patch
    ./route-ttable-limit.patch # no CVE
  ];
  # plugins are the system's
  autotools.flags = [
    "--with-plugindir=/usr/lib/alsa-lib"
    "--disable-python"
    "--disable-topology"
  ];
}
