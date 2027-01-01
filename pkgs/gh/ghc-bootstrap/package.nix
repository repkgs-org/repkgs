# Upstream's GHC bindist under our dynamic linker. The cabal build system uses it for every Haskell package,
# including pkgs/gh/ghc itself. Upstream has no bindist for riscv64, so that is Debian's .deb (LLVM backend,
# links libnuma)
{
  package,
  pkgs,
  buildPkgs,
  platform,
  on,
}:
let
  deb = platform.cpu == "riscv64";
in
package (
  {
    name = "ghc-bootstrap";
    prebuilt = true;
    platforms.cross = false;
    dependencies = [
      pkgs.gmp
      pkgs.ncurses
      pkgs.libffi
    ]
    ++ on deb [
      pkgs.numactl
      pkgs.llvm
    ];
    buildDependencies = on (!deb) [ buildPkgs.cpython ];
    phases = [
      {
        name = "install";
        run =
          if deb then
            ''
              require("@builder/ghc_bindist").install_deb(b)
            ''
          else
            ''
              -- configure runs bin/ghc-toolchain-bin and `make install` the installed ghc-pkg: the
              -- bindist must already run here, finish's implant over $out then only adjusts paths
              require("@builder/implant")(b, b.src)
              require("@builder/ghc_bindist").install(b)
            '';
      }
    ];
    bin = [
      "ghc"
      "ghc-pkg"
      "runghc"
    ];
    tests.version = "--numeric-version";
    exports = false;
  }
  # the .deb's version, not the upstream pin
  // on deb { version = "9.10.3"; }
)
