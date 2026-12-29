# upstream's std for the target, beside rust-bootstrap's host one when formatelf cross-builds
# (builder/systems/cargo.star overlays <toolchain>-std). Shares rust-bootstrap's sources.toml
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
          sh install.sh --prefix=$out --disable-ldconfig
          cd $out/lib/rustlib
          rm -rf install.log uninstall.sh components rust-installer-version manifest-*
        '';
      }
    ];
    exports = false;
  };
}
