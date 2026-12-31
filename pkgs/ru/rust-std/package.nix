# std for the target triple, built by the finished rust (x.py, library only) and linked with the
# target cc. cargo.star overlays it on rust's sysroot when cross compiling
{
  variant,
  pkgs,
  buildPkgs,
}:
variant pkgs.rust {
  dependencies.set = [ ];
  buildDependencies.set = [
    buildPkgs.rust
    buildPkgs.cpython
  ];
  phases.set = [
    "rust.std-configure"
    "rust.std-build"
    "rust.std-install"
  ];
  bin.set = [ ];
  tests.set = {
    run = false;
  };
}
