# upstream's std for the target, beside rust-bootstrap's host one when formatelf cross-builds
# (builder/systems/cargo.luau overlays <toolchain>-std). Shares rust-bootstrap's sources.toml
{
  variant,
  pkgs,
  platform,
}:
variant pkgs.rust-bootstrap {
  edit = spec: {
    inherit (spec) name prebuilt;
    source = "rust-std-${platform.cpu}";
    phases = [
      {
        name = "install";
        run = ''
          b.run { "sh install.sh --prefix=? --disable-ldconfig", b.out }
          local junk = "lib/rustlib/{install.log,uninstall.sh,components,rust-installer-version,manifest-*}"
          for _, f in b.out:glob(junk) do
            f:remove()
          end
        '';
      }
    ];
    exports = false;
  };
}
