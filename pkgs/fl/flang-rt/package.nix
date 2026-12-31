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
        vars = { inherit target; };
        run = ''
          # pkgs/ll/llvm/flang_rt.star: the modules of a variant are beside its base
          flang_rt.gfortran ${toolchain} ${flang} -- $target
        '';
      }
      {
        name = "hello.f90";
        run = ''
          printf 'program h\n use iso_fortran_env\n print *, compiler_version()\nend program\n' >hello.f90
          $out/bin/gfortran hello.f90 -o hello
          ${if platform.cross then "" else "./hello"}
        '';
      }
    ];
    # a build-machine program: no gfortran.exe to check on windows
    bin.set = lib.on (platform.os != "windows") [ "gfortran" ];
  }
