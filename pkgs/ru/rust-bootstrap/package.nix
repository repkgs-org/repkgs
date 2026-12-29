# Upstream's rustc + cargo + rust-std binaries under an ld.so launcher: the stage0 that builds
# `rust`, nothing else depends on it. `prebuilt = "ldso"` rather than the implant because
# formatelf, which does the implanting, needs cargo to exist first.
{
  package,
  pkgs,
  platform,
  sources,
}:
let
  components = [
    (sources.fetch "cargo-${platform.cpu}")
    (sources.fetch "rust-std-${platform.cpu}")
  ];
in
package {
  name = "rust-bootstrap";
  source = "rustc-${platform.cpu}";
  prebuilt = "ldso";
  dependencies = [
    pkgs.zlib
    pkgs.libgcc-shim
  ];
  phases = [
    {
      name = "install";
      vars.components = map toString components;
      run = ''
        for d in . $components; do
          sh $d/install.sh --prefix=$out --disable-ldconfig
        done
        rm -rf $out/lib/rustlib/${platform.rustTriple}/bin $out/etc
        # install.sh's bookkeeping names the prefix
        rm -f $out/lib/rustlib/install.log $out/lib/rustlib/manifest-*
        # rustc >= 1.90 links x86_64-linux-gnu through its "self-contained" gcc-ld/ld.lld, build
        # scripts included: make that cc's lld
        gcc_ld=$out/lib/rustlib/${platform.rustTriple}/bin/gcc-ld
        mkdir -p $gcc_ld
        ln -s $(realpath $(core.tool ld)) $gcc_ld/ld.lld
      '';
    }
  ];
  bin = [
    "rustc"
    "cargo"
  ];
  tests.version = "-V";
  exports = false;
}
