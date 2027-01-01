# Upstream's rustc, cargo and rust-std binaries, run by ld.so behind a launcher. They build `rust`, and also
# formatelf and git, which are needed before it. `prebuilt = "ldso"` because the implant is done by formatelf,
# which needs cargo to exist first
{
  package,
  pkgs,
  platform,
  sources,
}:
package {
  name = "rust-bootstrap";
  source = "rustc-${platform.cpu}";
  env.components = toString [
    (sources.fetch "cargo-${platform.cpu}")
    (sources.fetch "rust-std-${platform.cpu}")
  ];
  prebuilt = "ldso";
  dependencies = [
    pkgs.zlib
    pkgs.libgcc-shim
  ];
  phases = [
    {
      name = "install";
      run = ''
        for _, dir in lists.concat({ "." }, strings.words(b.env.components)) do
          b.run { "sh ?/install.sh --prefix=? --disable-ldconfig", dir, b.out }
        end
        local rustlib = b.out / "lib/rustlib"
        local bin = rustlib / b.platform.rustTriple / "bin"
        -- install.sh's bookkeeping names the prefix
        for _, p in lists.concat({ bin, b.out / "etc", rustlib / "install.log" }, rustlib:glob("manifest-*")) do
          p:remove()
        end
        -- rustc >= 1.90 links x86_64-linux-gnu through its "self-contained" gcc-ld/ld.lld, build
        -- scripts included: make that cc's lld
        (bin / "gcc-ld/ld.lld"):link(b.tool("ld"):real())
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
