# 7zz, the one archiver that reads .msi (OLE compound files) and .cab: the windows-sdk assemble
# step unpacks Microsoft's installers with it
{ package, platform }:
let
  arch =
    {
      x86_64 = "_x64";
      aarch64 = "_arm64";
    }
    .${platform.cpu} or "";
in
package {
  name = "7zip";
  # the clang makefiles are the unix build, windows has its own nmake ones
  platforms.posix = true;
  phases = [
    {
      name = "build";
      run = ''
        cd CPP/7zip/Bundles/Alone2
        make -j$njobs -f ../../cmpl_clang${arch}.mak CC=cc CXX=c++ O=$build (
          DISABLE_RAR_COMPRESS=true USE_ASM= LFLAGS_STRIP=
          "CFLAGS_WARN_WALL=-Wall -Wextra"
          "CFLAGS_DEBUG=-g -DNDEBUG"
        )
        core.install_bins $build 7zz
      '';
    }
  ];
  bin = [ "7zz" ];
  tests.version = "7zz --help";
}
