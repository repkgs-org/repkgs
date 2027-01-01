# The facts about cpus, operating systems and libcs. nix/config.site and the bootstrap recipes have a few more
#
#   binfmt     elf, macho or coff. Decides the linker flavor, PIC, crt objects, interpreter and launchers
#   march      flags for every cc call, via jig.json, on linux with `cf`, the cpu's control-flow protection
#   hardening  names from builder/hardening.luau that the cpu does not support
#   names      what other projects call the cpu, where that differs from our name
#   osNames    the same for the operating system
let
  # The parts of file names that depend on the binary format. `shlib` and `linklib` in builder/names.luau add
  # the version, whose place differs too
  extFor = binfmt: libc: {
    exe = if binfmt == "coff" then ".exe" else "";
    shared =
      {
        elf = ".so";
        macho = ".dylib";
        coff = ".dll";
      }
      .${binfmt};
    static = if libc == "msvc" then ".lib" else ".a";
    # The file that -l<name> finds, on platforms where that is not the shared library itself
    import =
      {
        msvc = ".lib";
        mingw = ".dll.a";
      }
      .${libc} or null;
  };
  oses = {
    linux.osNames = {
      cmake = "Linux";
      meson = "linux";
      mesonKernel = "linux";
      go = "linux";
      gyp = "linux";
      uname = "Linux";
    };
    windows.osNames = {
      cmake = "Windows";
      meson = "windows";
      mesonKernel = "nt";
      go = "windows";
      gyp = "win";
      uname = "Windows_NT";
    };
    macos.osNames = {
      cmake = "Darwin";
      meson = "darwin";
      mesonKernel = "xnu";
      go = "darwin";
      gyp = "mac";
      uname = "Darwin";
    };
  };
  cpus = {
    x86_64 = {
      names = {
        kernel = "x86";
        go = "amd64";
        gyp = "x64";
        openssl = "linux-x86_64";
      };
      march = [ "-march=x86-64-v3" ];
      cf = [ "-fcf-protection=full" ];
      interp.glibc = "ld-linux-x86-64.so.2";
    };
    aarch64 = {
      names = {
        kernel = "arm64";
        go = "arm64";
        gyp = "arm64";
        clang = "arm64";
        openssl = "linux-aarch64";
      };
      march = [ "-march=armv8.2-a+lse" ];
      cf = [ "-mbranch-protection=standard" ];
      interp.glibc = "ld-linux-aarch64.so.1";
    };
    riscv64 = {
      names = {
        kernel = "riscv";
        rust = "riscv64gc";
      };
      # -mno-relax: lld 21 does not adjust R_RISCV_IRELATIVE addends after relaxation. ld.so then jumps into the
      # middle of memcpy instead of its ifunc resolver, and every dynamic program segfaults
      march = [
        "-march=rv64gc"
        "-mabi=lp64d"
        "-mno-relax"
      ];
      # clang 23.1 segfaults with it when a stack frame is larger than 4 KiB
      hardening.zerocallusedregs = false;
      interp.glibc = "ld-linux-riscv64-lp64d.so.1";
    };
    # The LA64 v1.0 baseline (LA464), which all Loongson 3A5000 and later have
    loongarch64 = {
      names = {
        kernel = "loongarch";
        go = "loong64";
        gyp = "loong64";
      };
      march = [
        "-march=loongarch64"
        "-mabi=lp64d"
      ];
      # clang only supports it on x86, arm and riscv
      hardening.zerocallusedregs = false;
      interp.glibc = "ld-linux-loongarch-lp64d.so.1";
    };
    # POWER9 and later, little endian, ELFv2, IEEE long double, as current distributions ship it
    powerpc64le = {
      names = {
        kernel = "powerpc";
        go = "ppc64le";
        meson = "ppc64";
        gyp = "ppc64";
        qemu = "ppc64le";
        openssl = "linux-ppc64le";
      };
      # clang defaults to the IBM long double unless built with PPC_LINUX_DEFAULT_IEEELONGDOUBLE. It also warns
      # about -mabi= unless there is a glibc >= 2.32 at /lib64/ld64.so.2
      march = [
        "-mcpu=power9"
        "-mabi=ieeelongdouble"
        "-Wno-unsupported-abi"
      ];
      hardening.zerocallusedregs = false;
      interp.glibc = "ld64.so.2";

    };
  };
  mk =
    cpu: libc:
    let
      c = cpus.${cpu};
    in
    (removeAttrs c [
      "names"
      "cf"
    ])
    // rec {
      inherit cpu libc;
      march = c.march ++ c.cf or [ ];
      hardening = c.hardening or { };
      inherit (oses.linux) osNames;
      os = "linux";
      abi = "gnu";
      posix = true;
      binfmt = "elf";
      ext = extFor binfmt libc;
      names = builtins.mapAttrs (n: _: c.names.${n} or cpu) {
        kernel = null;
        go = null;
        rust = null;
        meson = null;
        qemu = null;
        gyp = null;
        clang = null; # for Apple triples
        openssl = null;
      };
      name = "${cpu}-linux";
      # One platform has three spellings: clang's -target, configure's --host (config.sub), and rustc's. They
      # are equal on linux but not on macos (arm64-apple-macos14, aarch64-apple-darwin), so there is no plain
      # `triple`
      clangTarget = "${cpu}-unknown-linux-${
        {
          glibc = "gnu";
          musl = "musl";
        }
        .${libc}
      }";
      gnuTriple = clangTarget;
      rustTriple = "${names.rust}-unknown-linux-${if libc == "musl" then "musl" else "gnu"}";
      opensslTarget = c.names.openssl or "linux64-${cpu}"; # names from the table in OpenSSL's Configure
      interp = if libc == "musl" then "ld-musl-${cpu}.so.1" else c.interp.glibc;
    };
  # The targets other than linux. They have no program interpreter: PE finds libraries beside the binary, Mach-O
  # by install name. macos and msvc use the vendor's libc, C++ library and SDK (pkgs/ap/apple-sdk,
  # pkgs/wi/windows-sdk). windows-gnu is mingw-w64 on UCRT with our libc++. `abi` tells the two windows targets
  # apart, `posix` stands for fork, signals and ttys, and `minos` is the oldest macOS supported
  given =
    cpu: o:
    let
      c = cpus.${cpu};
    in
    rec {
      inherit cpu;
      inherit (mk cpu "glibc") names;
      inherit (oses.${o.os}) osNames;
      name = "${cpu}-${o.os}";
      posix = o.os != "windows";
      interp = "";
      ext = extFor o.binfmt o.libc;
      march = o.march or c.march;
      hardening = { };
    }
    // o;
  msvc =
    cpu:
    given cpu rec {
      name = "${cpu}-windows-msvc";
      os = "windows";
      binfmt = "coff";
      libc = "msvc";
      abi = "msvc";
      clangTarget = "${cpu}-pc-windows-msvc";
      gnuTriple = clangTarget;
      rustTriple = clangTarget;
      opensslTarget = if cpu == "aarch64" then "VC-WIN64-CLANGASM-ARM" else "VC-WIN64A";
    };
  mingw =
    cpu:
    given cpu rec {
      name = "${cpu}-windows-gnu";
      os = "windows";
      binfmt = "coff";
      libc = "mingw";
      abi = "gnu";
      clangTarget = "${cpu}-w64-mingw32";
      gnuTriple = clangTarget;
      rustTriple = "${cpu}-pc-windows-gnullvm";
      opensslTarget = if cpu == "aarch64" then "mingwarm64" else "mingw64";
    };
  macos =
    cpu:
    given cpu rec {
      os = "macos";
      abi = "apple";
      binfmt = "macho";
      libc = "apple";
      minos = "14.0";
      clangTarget = "${cpus.${cpu}.names.clang or cpu}-apple-macos${minos}";
      gnuTriple = "${cpu}-apple-darwin";
      rustTriple = "${cpu}-apple-darwin";
      opensslTarget = "darwin64-${cpus.${cpu}.names.clang or cpu}";
      march = [ "-mcpu=apple-m1" ];
    };
in
rec {
  forSystem = system: libc: mk (builtins.head (builtins.split "-" system)) libc;
  byName = builtins.listToAttrs (
    map
      (p: {
        inherit (p) name;
        value = p;
      })
      (
        map (cpu: mk cpu "glibc") (builtins.attrNames cpus)
        ++ [
          (msvc "x86_64")
          (msvc "aarch64")
          (mingw "x86_64")
          (mingw "aarch64")
          (macos "aarch64")
        ]
      )
  );
}
