# The time zone database is the machine's: libc reads /usr/share/zoneinfo, then /etc/zoneinfo
# (NixOS), never its own prefix (pkgs/gl/glibc/glibc-tzdir-etc-zoneinfo.patch). The sandbox has
# neither, so check the paths compiled into the libc the binary loads, and one real lookup via TZDIR
load("checks.star", "done", "expect")

# the sandbox only holds the closure, so the one libc.so.6 in the store is the binary's
libc = glob("/nix/store/*-sysroot-*/lib/libc.so.6")[0]
dirs = [s for s in read(libc).split("\x00") if "zoneinfo" in s]
expect("zoneinfo directories are the system's: %s" % dirs, sorted(dirs) == ["/etc/zoneinfo/%s", "/usr/share/zoneinfo"])
zone = sh_out("TZDIR=$dir TZ=Test/Zone $tz", dir = getenv("fixtures") + "/zoneinfo", tz = getenv("pkg") + "/bin/tz")
expect("reads a zone file", zone.strip() == "TST")
done()
