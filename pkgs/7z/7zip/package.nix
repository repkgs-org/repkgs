# 7zz, the one archiver that reads .msi (OLE compound files) and .cab: the windows-sdk assemble
# step unpacks Microsoft's installers with it
{ package }:
package {
  name = "7zip";
  # the clang makefiles are the unix build, windows has its own nmake ones
  platforms.posix = true;
  phases = [
    {
      name = "build";
      run = ''
        local arch = if b.platform.cpu == "x86_64" then "_x64" elseif b.platform.cpu == "aarch64" then "_arm64" else ""
        b.run {
          [[
            make -j? -f ../../cmpl_clang?.mak CC=cc CXX=c++ DISABLE_RAR_COMPRESS=true USE_ASM=
              CFLAGS_WARN_WALL="-Wall -Wextra" LFLAGS_STRIP= CFLAGS_DEBUG="-g -DNDEBUG" O=?
          ]],
          b.njobs,
          arch,
          b.build,
          cwd = b.cwd / "CPP/7zip/Bundles/Alone2",
        }
        core.install_bins(b, b.build, { "7zz" })
      '';
    }
  ];
  bin = [ "7zz" ];
  tests.version = "7zz --help";
}
