# OpenJDK from source, headless (no X11 in the set yet), booted by jdk-bootstrap.
{
  package,
  pkgs,
  buildPkgs,
  platform,
  on,
}:
package {
  name = "jdk";
  # HotSpot's LoongArch port is Loongson's fork, not in mainline
  platforms.cpu = [
    "x86_64"
    "aarch64"
    "riscv64"
    "powerpc64le"
  ];
  dependencies = [
    pkgs.zlib
    pkgs.libpng
    pkgs.freetype
    pkgs.alsa-lib
    pkgs.libffi
    pkgs.cups-headers # headers only, for the target
    pkgs.fontconfig-headers
  ];
  buildDependencies = [
    buildPkgs.jdk-bootstrap
    buildPkgs.autoconf # the repo ships no generated configure
    buildPkgs.bash
    buildPkgs.zip
    buildPkgs.unzip
  ]
  ++ on platform.cross [ buildPkgs.jdk ];
  patches = [ ./upstream-riscv-float-type.patch ];
  phases = [
    {
      name = "configure";
      vars = { inherit (platform) cross; };
      run = ''
        # jdk.jpackage uses std::nothrow without <new> (libstdc++ and older libc++ had it
        # transitively). tstrings.h is the header all of it includes
        replace src/jdk.jpackage/share/native/common/tstrings.h "#include <string>" "#include <new>
        #include <string>"
        flags=()
        if test $cross = true; then
          flags=(
            --openjdk-target=${platform.gnuTriple}
            --with-build-jdk=$(core.tool_root jdk)
            BUILD_CC=$CC_FOR_BUILD
            BUILD_CXX=$CXX_FOR_BUILD
          )
        fi
        # not autotools proper: its own wrapper, and it wants bash
        bash configure (
          $flags
          --prefix=$out
          --with-boot-jdk=$(dirname $(dirname $(core.tool java)))
          --with-toolchain-type=clang
          --enable-headless-only
          --disable-warnings-as-errors
          --disable-precompiled-headers
          --with-native-debug-symbols=internal
          --with-stdc++lib=dynamic
          --with-zlib=system --with-libpng=system --with-freetype=system
          --with-giflib=bundled --with-libjpeg=bundled --with-lcms=bundled --with-harfbuzz=bundled
          --with-cups-include=$(core.dep_root cups-headers cups)/include
          --with-fontconfig-include=$(core.dep_root fontconfig-headers fontconfig)/include
          --with-jobs=$njobs
          --with-version-build=1 --with-version-pre= --with-version-opt=pkgs
          --with-vendor-name=pkgs
          # reproducible: fixed timestamps and "build user". jar --date rejects anything before
          # 1980-01-01T00:00:02Z (DOS time, 2 s granularity), two seconds past SOURCE_DATE_EPOCH
          --with-source-date=315532802 --with-hotspot-build-time=1980-01-01T00:00:02
          --with-build-user=pkgs
        )
      '';
    }
    {
      name = "build";
      run = "make images JOBS=$njobs LOG=info";
    }
    {
      name = "install";
      run = ''
        mkdir -p $out
        for img in build/*/images/jdk; do
          for d in bin conf include jmods lib release; do cp -r $img/$d $out; done
        done
      '';
    }
  ];
  bin = [
    "java"
    "javac"
    "jar"
  ];
  exports = false;
}
