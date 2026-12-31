# The JDK dlopens libfontconfig at run time and only needs its headers to build. Real fontconfig
# (a package of its own once something links it) reads the system's /etc/fonts anyway.
{ package }:
package {
  name = "fontconfig-headers";
  phases = [
    {
      # meson fills fontconfig.h.in from the cache versions in meson.build. Only a snapshot has a
      # next cache version
      name = "fontconfig.h";
      run = ''
        version=$(sed -n 's/^cacheversion = \([0-9]*\)$/\1/p' meson.build)
        compat=$(sed -n 's/^cachemincompat = \([0-9]*\)$/\1/p' meson.build)
        snap=$(sed -n 's/^cachesnapversion = \([0-9]*\)$/\1/p' meson.build)
        test -n $version
        test -n $compat
        test $snap = 0
        sed (
          -e s/@CACHE_VERSION@/$version/ -e s/@CACHE_MIN_COMPAT_VERSION@/$compat/
          -e s/@CACHE_SNAP_VERSION@/0/ -e s/@NEXT_CACHE_VERSION@/0/
        ) fontconfig/fontconfig.h.in >fontconfig/fontconfig.h
        ! grep '@[A-Z_]*@' fontconfig/fontconfig.h
      '';
    }
  ];
  install."include/fontconfig/" = [
    "fontconfig/fontconfig.h"
    "fontconfig/fcfreetype.h"
    "fontconfig/fcprivate.h"
  ];
}
