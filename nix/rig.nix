# rig with the Go, sh and bsdtar of nixpkgs, for what runs outside of the set
{ pkgs }:
import ../pkgs/ri/rig/build.nix {
  inherit (pkgs.stdenv.hostPlatform) system;
  sh = pkgs.runtimeShell;
  bsdtar = "${pkgs.libarchive}/bin/bsdtar";
  goroot = "${pkgs.go}/share/go";
}
