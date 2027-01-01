{ package }:
package {
  name = "lowdown";
  # oconfigure knows ELF and Mach-O shared libraries
  platforms.posix = true;
  uses = [ "make" ];
  patches = [ ./upstream-portable-make.patch ];
  # oconfigure takes KEY=value, not --prefix. seccomp probes the build machine's uname -m
  make.configureScript = "none";
  phases.before."make.build" = [
    {
      name = "oconfigure";
      run = ''
        (b.cwd / "configure.local"):write [[
        HAVE_SECCOMP_FILTER=0
        HAVE_SANDBOX_INIT=0
        HAVE_PLEDGE=0
        ]]
        -- dash: it relies on echo expanding \n
        local suffix = if b.platform.os == "macos" then "dylib" else "so"
        b.run {
          "sh ./configure PREFIX=? MANDIR=?/share/man LINK_METHOD=shared LINKER_SOSUFFIX=?",
          b.out,
          b.out,
          suffix,
        }
        b.env.LD_LIBRARY_PATH = b.cwd.text -- for regress
      '';
    }
  ];
  make.testTarget = [ "regress" ];
  make.installTarget = [
    "install"
    "install_shared"
  ];
  bin = [
    "lowdown"
    "lowdown-diff"
  ];
}
