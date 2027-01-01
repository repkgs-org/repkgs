# Temurin's OpenJDK under our dynamic linker: the boot JDK for pkgs/jd/jdk (building OpenJDK N
# takes a JDK N or N-1). Build tool only.
{
  package,
  pkgs,
}:
package {
  name = "jdk-bootstrap";
  prebuilt = true;
  # what libawt/libfontmanager/libjsound link. The X11 ones are absent: javac never loads them
  dependencies = [
    pkgs.zlib
    pkgs.alsa-lib
    pkgs.freetype
  ];
  phases = [
    {
      # X11 AWT and its dependents would fail the implant for want of libX11 & co. The riscv64
      # tarball is headless and has none
      name = "prune";
      run = ''
        for _, name in w "libawt_xawt.so libsplashscreen.so libjawt.so" do
          (b.cwd / "lib" / name):remove()
        end
      '';
    }
  ];
  install."." = [
    "bin"
    "conf"
    "include"
    "jmods"
    "lib"
    "release"
  ];
  bin = [
    "java"
    "javac"
  ];
  exports = false;
}
