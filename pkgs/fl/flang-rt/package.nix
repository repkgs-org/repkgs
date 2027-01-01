# The Fortran runtime for the target (libflang_rt.runtime.a, intrinsic .mod files), compiled
# by the build machine's flang, plus jig as bin/{gfortran,flang,fortran} with a jig.json that
# runs that flang against cc's sysroot and this runtime
{
  variant,
  pkgs,
  buildPkgs,
  platform,
  lib,
  toolchain,
}:
let
  flang = "${buildPkgs.flang}/bin/flang";
  ppc64le = platform.cpu == "powerpc64le";
  # flang rejects the clang-only per-cpu flags (-mabi, -mbranch-protection, ...)
  target = [
    "--target=${platform.clangTarget}"
  ]
  ++ builtins.filter (f: builtins.match "-m(arch|cpu)=.*" f != null) platform.march
  ++ [ "--sysroot=${toolchain.sysroot}" ];
in
import ../../ll/llvm/subproject.nix
  {
    inherit variant pkgs buildPkgs;
    inherit (pkgs) llvm;
    buildLlvm = buildPkgs.llvm;
  }
  "runtimes"
  {
    name.set = "flang-rt";
    patches.set = lib.on (platform.os == "windows") [ ./mingw.patch ];
    cmake.defs.merge = {
      LLVM_ENABLE_RUNTIMES = "flang-rt";
      LLVM_DEFAULT_TARGET_TRIPLE = platform.clangTarget;
      CMAKE_Fortran_COMPILER = flang;
      CMAKE_Fortran_COMPILER_WORKS = true;
      CMAKE_Fortran_FLAGS = lib.join " " target;
      FLANG_RT_INCLUDE_TESTS = false;
      # IEEE long double would need __fixkfti and quadmath support compiler-rt lacks. flang has no
      # REAL(16) on ppc64le, so IBM long double loses nothing
      CMAKE_CXX_FLAGS = lib.when ppc64le "-mabi=ibmlongdouble";
      HAVE_LDBL_MANT_DIG_113 = lib.when ppc64le false;
      FOUND_LIBMF128 = lib.when ppc64le false;
    };
    # a static runtime, nothing of llvm is linked (LLVM_DIR still finds its cmake files)
    dependencies.set = [ ];
    # linux and mingw. msvc builds a set of differently named runtimes this conf does not name
    platforms.set.libc = [
      "glibc"
      "musl"
      "mingw"
    ];
    phases.after.set."cmake.install" = [
      {
        name = "gfortran";
        run = ''
          -- on windows the static runtime is .static (beside where a DLL's import library would
          -- go), flang links -lflang_rt.runtime
          for _, f in b.out:glob("lib/clang/*/lib/*/libflang_rt.runtime.static.a") do
            f:copy(f.parent / "libflang_rt.runtime.a")
          end
          -- "@/" is jig's own prefix (driver.cc), so the conf survives the move to the store
          local function in_prefix(glob: string): string
            local dir = b.out:dirs(glob)[1]
            assert(dir, `no {glob} in the output`)
            return `@/{dir:from(b.out)}`
          end
          local fflags = {
            "-B${toolchain}/bin",
            ${lib.join ", " (map builtins.toJSON target)},
            `-resource-dir={b.platform.sysroot}/lib/clang`,
            "-rtlib=compiler-rt",
            "-fintrinsic-modules-path",
            in_prefix("lib/clang/*/finclude/flang/*"),
            `-L{in_prefix("lib/clang/*/lib/*")}`,
          }
          local conf = lists.filter(b.json.pairs(b.json.read("${toolchain}/etc/jig.json")), function(entry)
            return not table.find(w "flags cxxflags prefix-map", entry[1])
          end)
          conf = lists.concat(conf, { { "fc", "${flang}" }, { "fflags", fflags } } :: { { any } })
          local bin, etc = (b.out / "bin"):mkdir(), (b.out / "etc"):mkdir();
          (etc / "jig.json"):write(b.json.encode(b.json.object(conf), 2))
          b.path("${toolchain}/etc/roots"):real():copy(etc / "roots")
          b.path("${toolchain}/bin/jig"):real():copy(bin / "jig")
          for _, name in w "gfortran flang fortran" do
            (bin / name):link("jig")
          end
        '';
      }
      {
        name = "hello.f90";
        run = ''
          (b.cwd / "hello.f90"):write [[
          program h
           use iso_fortran_env
           print *, compiler_version()
          end program
          ]]
          b.run { "?/bin/gfortran hello.f90 -o hello", b.out }
          if not b.platform.cross then
            b.run "./hello"
          end
        '';
      }
    ];
    # a build-machine program: no gfortran.exe to check on windows
    bin.set = lib.on (platform.os != "windows") [ "gfortran" ];
  }
